# Changelog

Notable changes to dot-parser. During `0.x`, minor versions may break
compatibility, including diagnostic codes and enum values. Breaking changes
are marked; no compatibility shims are kept.

## Unreleased

Changes on `main` since 0.5.0. They are not in a release yet, and they need
Zig 0.17.0.

This adds an optional graph layer for DOT (`dot.ir`), events for building your
own output from a DOT parse, a third module for checking string values, and
more Graphviz label checks. Partial DOT results for editors now keep the
statements after an error, too.

### Added

- **[Graphviz enum attributes](docs/IR.md#graphviz-enum-attributes).**
  Read `rankdir`, `outputorder` and `clusterrank` on the graph root and
  `dir` on edges with the same calls and sessions as numeric attributes.
  Tags preserve case, so `rankdir=LR` returns `.LR`. A missing `dir` gives
  `null` and `dir=none` gives `.none`.
- **[Numeric Graphviz attributes](docs/IR.md#numeric-graphviz-attributes).**
  Use `try dot.ir.graphviz.read(node, .width)` to resolve and check one
  effective value. Also supports `height`, `fontsize`, `penwidth` and
  `arrowsize`. Bounded calls and sessions share a budget across lookup and
  conversion. Partial graphs retain provisional values and their problems.
- **[Custom IR value readers](docs/IR.md#custom-value-readers).** Declare a
  reader on your struct for `value.read(T)` or select one with `value.readAs(R)`.
  Both support bounded calls, resumable sessions and application errors
  with original source locations. See the [percentage example](examples/custom_reader.zig).
- **[Typed IR values](docs/IR.md#typed-value-reads).** Read an effective
  attribute as an integer, `f32`, `f64`, boolean or enum with `try value.read(T)`. Use
  `readWith` for limits and cancellation or `IR.readSession` to pause and
  get original source locations for failed conversions. Reads allocate no
  heap memory and preserve the original spelling and operands. Float reads
  preserve signed zero and report `ValueUnderflow` when a nonzero decimal
  rounds to zero.
- **[Label port lookup](docs/IR.md#resolve-label-ports).** Opt in with
  `markup.Profile(.{ .ports = true })` and DOT markup retention. Resolve a
  tail or head to its table or cell, stream matches or run either query in
  small steps. Custom processors can provide their own declarations.
- **Markup results in the graph layer.** `IR.From(Dot)` builds complete or
  partial graphs with your DOT profile. Use `result.lookupMarkup(part)` to
  visit retained label trees or `Source.bindMarkup` to borrow existing
  results, including delayed selections. Lookup never parses the label again.

- **DOT event boundaries.** Opt-in `observations.delimiter` reports brace and
  bracket tokens, including recovery boundaries; `statement_extents` fills
  commit spans, and `coverage` adds retained-end/root-closed facts to the bound
  result. `Observations.all` now includes delimiter callbacks. Extents and
  coverage remain independent opt-ins; ordinary parsing is unchanged.
  `zig build bench-event-boundaries -Doptimize=fast` reports their costs.
- **Semantic graph layer, `dot.ir`.** It turns an accepted DOT document into a
  graph: one node per name (`a` and `"a"` are the same node), subgraph
  membership, and the effective attributes of each node, edge and graph after
  defaults and later updates, with where each value came from. Edge sets such
  as `a -> { b c }` stay compact until you ask for individual edges.
  `dot.ir.parse` parses, checks and builds the graph in one call; ordinary
  parsing doesn't run or allocate any of it. See
  [Semantic graph](docs/IR.md).
  - **Construction from events.** `IR.FromEvents(Dot).parse` checks and builds a
    complete graph without retaining a Document. It binds the DOT profile,
    stages active statements and shares IR semantics, limits and cancellation.
    The existing Document route stays the default. Diagnostic order can differ;
    staging and growable output can cost more on giant statements.
    Node-only chains use a direct construction path; large construction pools
    use pages to reduce repeated copying, with final storage unchanged.
  - **Outlines during event construction.** `IR.FromEvents(Dot).Observe(Consumer)`
    forwards the same DOT events before their IR work. The required `.observer`
    owns its outline; subscriptions, extents, recovery and scope context follow
    standalone events. Callback errors retain their type, and `.stop` returns
    `ObserverStopped`. `checking.coverage` is available in both bindings.
  - **Partial construction from events.** `EventIR.parsePartial` returns the
    existing `PartialGraph`, retaining committed later statements and nested
    children of abandoned statements, with gaps and qualified query answers.
    Observer recovery is independent: ending an observer's delivery after a
    syntax error does not disable IR retention. Explicit observer stops/errors
    and operational failures still prevent publication.
  - **Fixed storage for event construction.** `parseIn` / `parsePartialIn` and
    `FixedSession` / `FixedPartialSession` use caller-owned graph and scratch
    pools. Bounds are explicit (`parseBounds`); partial recovery bookkeeping
    is optional. Exact-fit storage succeeds, shortages report their resource
    and publish no graph, and construction never uses a query allocator.
    `bench-ir-fixed-events` compares the whole fixed Document/event routes.
  - **Resumable construction from events.** `EventIR.Session` and
    `PartialSession` share a grant across DOT, validation and IR construction,
    with no hidden Document or measuring pass. They preserve observer forwarding,
    independent recovery, limits and cancellation. This increment accepts UTF-8
    and ASCII; native-encoding sessions and fixed event storage remain pending.
    The existing one-shot/default paths remain separate.
    Scanner and name-hashing runs share the same credit and cancellation
    boundaries with less dispatch overhead; nesting scratch grows only before
    a possible scope push and is released before final IR publication.
  - **Reading the graph.** Node, subgraph and edge views; `findNode`,
    `hasEdge` and membership queries; attribute lookup and listing; value views
    that keep the original spelling and print the joined value with `{f}`; edge
    ports with `tailPort()` / `headPort()`, including ports written as `a:p`.
  - **Edges when you ask.** `edgeIterator` gives edges one at a time.
    `materialize` builds the whole edge list once, with each edge's final
    attributes. Optional adjacency (`.adjacency = .forward`, `.backward` or
    `.all`) lets you walk the edges at each node.
  - **Unfinished files.** `dot.ir.parsePartial` and `lowerPartial` build a
    graph from a file with syntax errors. Answers that the missing text could
    still change come back as unknown (`Knowledge(T)`).
  - **Compile-time choices.** `.capabilities.attributes = false` keeps only
    nodes, subgraphs and connections. `.indexes` adds optional lookup indexes
    for repeated queries.
  - **Limits, small steps and fixed memory.** Building the graph, expanding
    or streaming edges, and the `With` forms of queries and attribute reads
    count work, memory, edges and pairs against limits with finite defaults,
    and can be cancelled. Plain accessors such as `node.attribute(key)` are
    unmetered. Sessions run in small steps for building the graph, building
    the edge list, streaming edges, edge and membership queries, and attribute
    lookups. The `In` variants (`lowerCompleteIn`,
    `materializeIn`, `edgeIteratorIn`, `attributesIn` and their sessions) use
    caller-owned buffers instead of an allocator.
  - 13 runnable examples, `zig build test-ir`, `zig build fuzz-ir` and
    `bench-ir` benchmarks.
- **DOT events.** `dot.Profile(...).Events(Consumer)`, or
  `dot.Events(Consumer)`, sends parse events straight to your own type, so you
  can build an index, an outline or your own graph without the library's
  document. It works in one call, with fixed scratch (`parseIn`) and in UTF-8
  sessions. A consumer can also ask for early observations (names and
  statement starts before a statement finishes) and previews of unfinished
  tokens, for live outlines in editors. Complete names arrive as `dot.Name`;
  `identifier.fromName` hashes and compares them without checking the spelling
  again. See [DOT events](docs/EVENTS.md).
- **`string_processor`, a third module** for checking string values on their
  own: exact matches (`equals`), allowed values (`one_of`) and your own
  validators, with optional ASCII or full Unicode case-insensitive comparison,
  step-by-step sessions and cancellation. It allocates nothing. Logical
  readers (`dot.identifier.LogicalReader`, `markup.LogicalReader`) give it the
  decoded value of a DOT name or markup text, and findings point at the
  original bytes. See [Standalone string checks](docs/STRINGS.md).
- **String checks on DOT and markup attributes.** Bind a string processor with
  `.processors.string`, then choose `.process` for the attributes to check in
  `.policy.attributes`. Without that choice, values pass through unchecked.
  See [attribute processing](docs/STRINGS.md#attribute-processing-in-dot-and-markup).
- **More Graphviz label checks.** In Graphviz mode, markup also checks which
  elements may contain which, attribute values and required attributes, and
  HTML 4 named references such as `&nbsp;`. Each check has its own setting:
  `validation.graphviz.invalid_content`, `invalid_value` and
  `unknown_reference`. Empty labels (`label=<>`) pass the content check;
  labels containing only line breaks or comments do not. See
  [Graphviz vocabulary](docs/MARKUP.md#graphviz-vocabulary), and the breaking
  change below.
- **Graphviz attribute names in DOT.** `validation.graphviz.unknown_attribute`
  (off by default) reports attribute names that Graphviz doesn't document.
  `dot.attribute_catalog` lists the 177 documented attributes.
- **`execution.cancellation_interval`** for DOT and markup (default 1). The
  cancellation hook is checked at least every that many work steps. A larger
  value means fewer hook calls and a slower response to a cancel.
- **Editor helpers.**
  - `location.textPosition` turns a byte offset into a zero-based line and a
    UTF-8, UTF-16 or code-point column, optionally rounded to whole characters.
  - `inspectSource` tells you which encoding a file would be read as, or why
    it can't be read, without parsing it. `check_file` uses it.
  - `Document.capacities()` gives a document's pool sizes, to reuse as size
    hints for the next parse.
  - `identifier.hash` / `identifier.eql` and `Document.hashIdentifier` /
    `identifiersEqual` compare names by value without allocating.
- **`console.printDiagnostics(io, items, options)`** prints numbered diagnostic
  boxes to standard error through the `Io` you pass in, using a fixed buffer
  and no allocation.
- **Build steps:** `check` (all tests, examples and build checks), `test-ir`,
  `test-string`, `test-logical`, `fuzz-ir`, `check-tools`, `check-unicode`,
  `check-wasm`, `perf-string`, `bench-linking`, `generate-console-widths`,
  `generate-string-casefold`, and benchmarks for the new features. The Unicode
  table generators are Zig programs now, so regenerating tables no longer
  needs Python.

### Changed

- **Breaking:** requires Zig 0.17.0. For Zig 0.16.0, use the `v0.5.0` tag.
  Build commands use Zig 0.17's optimize names, such as `-Doptimize=fast`
  instead of `-Doptimize=ReleaseFast`.
- **Breaking:** Graphviz markup mode, the default, now runs the new content,
  attribute-value and reference checks as errors. Labels that passed in 0.5.0
  can fail now, on their own and when checked from DOT. Turn each check off
  with its `validation.graphviz` setting, or use `.mode = .structural`.
  Parsing alone is unchanged.
- **Breaking:** markup profiles with run-time settings (`runtime_policy =
  true`) now return `error.InvalidCancellationInterval` for an interval of 0,
  so `prepare`, the parse and validate calls, and session `init` and `reset`
  need `try`. `markup.PolicyValidation` can now be `.invalid`. DOT's policy
  error set and `dot.PolicyIssue` gain the same case.
- **Breaking:** partial DOT results (`retention.partial = true`) now also keep
  the completed statements after a syntax error, not only the part before it.
  See [Keep the finished part of a DOT file](docs/EDITORS.md#keep-the-finished-part-of-a-dot-file).
  - `Document.skippedRanges()` lists the gaps, and `firstUnrepresented()`
    gives the first byte that isn't covered.
  - `unrepresented()` now covers only an unfinished end of the file, so it can
    be null for a partial document.
  - `Document.order` can contain `skipped_start` and `skipped_end` entries.
    The statement views skip them; exhaustive switches on `StatementId` must
    handle them.
  - `Document.root_closed` says whether the root's closing `}` was read.
- **Breaking:** new enum values. Exhaustive switches must handle the new DOT
  and markup diagnostic codes and markup detail kinds, `Feature.string_value`
  in both parsers, and markup's `ReferenceCatalog.graphviz`.
- Error recovery resumes in more places. You can now see independent errors
  that 0.5.0 missed, and fewer follow-on errors: `digraph { a -> { b -> } -> c; }`
  reports one error, not two.
- A cancellation hook may now call its own session's `cancel()`, in DOT and
  markup sessions (and the new IR and string sessions). The session stops
  before another work step, even if the hook then returns `false`. Any other
  call back into the session from a hook is still not allowed.
- **Breaking:** with UTF-16, UTF-32 or ASCII input, a cancel requested before
  parsing starts now gives the usual `cancelled` result, as UTF-8 input does,
  instead of `error.Cancelled`, which is no longer in `encoding.InputError`.
  `validate` on a profile that reads several encodings now reports
  `.unsupported_encoding` (markup:
  `completion.unsupported_encoding`) instead of returning
  `error.UnsupportedEncoding`.
- Linking the public scalar lexer or checked-name helpers no longer slows
  ordinary parsing through shared scanner code generation (F5). Parser-only
  machine code and metering/cancellation accounting are unchanged in the
  measured Fast, Safe and Small builds. See the
  [measurements](docs/PERFORMANCE.md#parser-recognized-names).

### Fixed

- `a---1` and `a---.5` are read as `a -- -1` and `a -- -.5`, as Graphviz reads
  them. 0.5.0 rejected them with a fix marked machine-applicable that changed
  the node name, and lenient mode built `a -- 1`.
- Reading a UTF-16 name that contains `\` followed by an unpaired high
  surrogate no longer runs past the end of the name. This affected the
  `identifier` helpers, validation and label checking on UTF-16 input.
- Validating a partial DOT document no longer reports a port from the
  statement that failed to parse.
- Markup with an explicit `.encoding` no longer reports a UTF-16 or UTF-32 byte
  order mark at the start as an unsupported encoding. The explicit choice wins,
  as documented.

## 0.5.0 — 2026-10-12

Changes since 0.4.0. This is an experimental, breaking minor release.
Both `dot_parser` and `markup_parser` share this package version.

This release adds results for editors, UTF-16 and UTF-32 input, and checks
for Graphviz's tag and attribute names, which markup now uses by default. It
still keeps your source as written and never builds a repaired tree. Full
Graphviz label rules and step-by-step parsing of UTF-16 and UTF-32 are future
work.

### Added

- **Other source encodings.** `source_encodings` on `dot.Profile` and
  `markup.Profile` chooses which readers are built in: UTF-8 (the default),
  ASCII only, UTF-16 and UTF-32. A byte order mark or the `.encoding` call
  option picks the reader for each file. Files are read without converting
  them, and positions stay in the original bytes. Step-by-step sessions for
  UTF-16 and UTF-32 aren't available yet. See
  [Source encodings](docs/ENCODINGS.md).
- **Results for editors**, all off by default. See
  [Using it in an editor](docs/EDITORS.md).
  - DOT and markup `retention.partial` keep the finished part of a file after
    an error.
  - DOT `retention.markup` keeps the tree of each checked label.
    `requestMarkup` and `processPendingMarkup` check chosen labels later, in
    the same result.
  - DOT `retention.comments` keeps comments, with an optional
    `limits.max_comments`. `lexer.WithComments` returns them as tokens.
  - Documents, subgraphs, elements and labels say whether they are complete,
    separately from whether they are valid.
- **Graphviz markup mode**, `.mode = .graphviz`. It checks tag and attribute
  names against Graphviz's list and matches tags ignoring ASCII case. Where
  tags may appear and attribute values aren't checked yet.
- **Closing-tag typo recovery**, `closing_tag_recovery`. A closing tag with a
  small typo, like `</TABEL>` for `<TABLE>`, still closes its element, so one
  typo doesn't cause more errors later. The mismatch is still reported, and
  nothing is rewritten.
- `dot.requiredValidationScratch(&document)` gives the exact scratch space
  validation needs for a document.

### Changed

- **Breaking:** `validation.invalid_utf8` is now `validation.invalid_encoding`
  in both parsers, still off by default. It checks the text in the file's
  encoding: ASCII, UTF-8, UTF-16 or UTF-32. Diagnostic codes, markup's
  `checks.invalid_utf8` and `NameProblem.invalid_utf8` are renamed to match,
  and the diagnostic detail now holds the encoding and the bad code unit
  instead of a byte.
- **Breaking:** DOT's encoding check no longer looks inside HTML-like labels.
  The label checker's own `invalid_encoding` covers them; when labels aren't
  checked, nothing does.
- **Breaking:** markup now defaults to `.mode = .graphviz`, including the
  presets and labels checked from DOT. Set `.mode = .structural` for the 0.4.0
  behaviour.
- **Breaking:** markup now defaults to `closing_tag_recovery = .one_edit`, so
  diagnostics after a mistyped closing tag can change. `.exact` gives the 0.4.0
  behaviour.
- **Breaking:** `effectiveKind` returns `?GraphKind`. It is `null` only for an
  unfinished document whose kind can't be known yet.
- **Breaking:** DOT validation can return `.unsupported_encoding`, and markup
  validation `completion.unsupported_encoding`. Exhaustive switches must
  handle them.
- **Breaking:** `insufficient_scratch.required_attribute_keys` now gives the
  exact amount needed, which is usually less than the attribute count it
  reported before.
- **Breaking:** for custom processors, `console.Adapter.headline` takes the
  source positions: `headline(diagnostic, positions, writer)`.

## 0.4.0 — 2026-10-05

Changes since 0.3.0. This is an experimental, breaking minor release.
Both `dot_parser` and `markup_parser` share this package version.

### Added

- **`markup_parser`**, a second, independent module for HTML-like markup:
  elements, quoted attributes, references, comments and CDATA. It has optional
  validation (duplicate attributes, UTF-8, XML 1.0 names, known references),
  error recovery that never returns a partial tree, fixed buffers, step-by-step
  sessions, and a `presets.untrusted` policy. It works on its own or with DOT.
- **Checking HTML-like labels in DOT.** Bind a label checker with
  `Profile(.{ .processors = .{ .markup = ... } })` to check every `<...>` value
  while parsing, with one diagnostic bag for both. Or check chosen values
  afterwards with `dot.identifier.parts`. You can also bind your own processor.
  The `markup` setting (`.none`, `.passthrough`, `.process`) chooses whether
  labels are checked.
- **Settings.** `dot.Profile(...)` with one typed `Policy`, fixed at compile
  time by default, with opt-in run-time changes and `standard`/`lenient`
  presets. It covers limits, error handling, scanner choice, step-by-step
  execution, lenient syntax, optional checks (UTF-8, repeated attributes,
  restrictions) and graph-kind rules (`graph.treated_as`, `.conform_to_kind`).
- **Diagnostics.** `GrowableDiagnosticBag` (stops at 1,024 entries by default),
  `console.renderList`, Unicode-aware console output, the `diagnostics.fixes`
  and `diagnostics.unsupported` settings, and codes for the new checks and
  lenient syntax.
- Results report `completion`, `syntax_errors`, `accepted_deviations`,
  `warnings` and `diagnostic_stop`.
- The `quick_start` and `custom_processor` examples, and rewritten,
  task-based documentation.

### Changed

- **Breaking:** recovering from syntax errors is now the default. The
  `recovery` option and `Recovery` type are replaced by `Policy.on_error` and
  `OnError`: `.collect` (default) or `.fail_fast`.
- **Breaking:** limits and error handling move from parse options into
  `Policy`. `max_nesting` is now a `u32`.
- **Breaking:** `FixedSession(ExecutionFeatures)` is replaced by
  `Profile(...).Session`. `BoundedSession` stays.
- **Breaking:** the root-file `dot_parser_options.lexer_backend` option is
  replaced by `Policy.scanner`; use `lexer.For(backend)` for direct lexer use.
  The `lexer.Backend`, `lexer.backend` and `lexer.default_backend` names are
  removed.
- **Breaking:** `GraphKind` now means the effective kind and includes
  `.generic`. `Document.kind` uses the new `DeclaredGraphKind`.
- **Breaking:** `ParseOutcome` gains `.diagnostic_stopped` and
  `.processor_stopped`. One-shot calls can now return `.cancelled` when
  cancellation is enabled.
- **Breaking:** a full `FixedDiagnosticBag` now stops the run instead of
  dropping later findings. For the old behaviour, use
  `reporting.FixedBag(Diagnostic, N, .omit)`.
- **Breaking:** `console.renderBoxedList` takes a caller-owned location array
  before the writer. `locationCapacity(items)` gives its size.
- **Breaking:** HTML-like identifiers are now accepted and kept as written,
  instead of being reported as unsupported. Set `markup = .none` for the old
  behaviour. A bad `+` join now reports an `expected_string_part` payload.
- Sources moved to `src/dot/`, `src/markup/` and `src/common/`. Module names
  are unchanged, but builds that wire source files directly must also provide
  the `parser_support` module.

### Fixed

- After recovering inside an attribute list, end-of-input errors point at the
  open scope and suggest `}` instead of `]`.
- The console escapes file names and keeps excerpt searches bounded on very
  long lines.

## 0.3.0 — 2026-09-19

Improve diagnostics and tooling, support non-ASCII bare identifiers, and reduce
position-tracking overhead. Add opt-in statement recovery, typed fix suggestions,
exact pool measurement and a block scanner alongside the scalar default.
This is an experimental, breaking minor release. HTML-like identifiers
and the planned markup subsystem are deferred until after this release.

### Changed

- Removed `diagnostic.Feature.non_ascii_identifier` now that the feature is
  supported, following the experimental `0.x` policy. HTML identifiers remain
  the only deferred lexical feature.
- Positions are byte offsets only. `Span` is `{ start: u32, len: u32 }`,
  eight bytes, and `Range` is the same type; `Diagnostic.span.start`,
  `Fix.span`, `Related.span`, token and event spans no longer carry a line
  or column. Derive them from the source when showing a position:
  `span.locate(source)` for one, `location.PositionCursor.locate` for many
  (any order; one shared scan when ascending). `Range.fromSpan`, `toSpan`
  and `PositionCursor.spanFor` are gone. `console.render` takes
  `RenderOptions`; with `source` set, every renderer prints line and byte
  column exactly as before, and without it prints the offset.
- Sources are limited to `2^32 - 1` bytes and refused before scanning when
  oversized (`resource_exhausted` / `source_range`). Remove the former
  `StorageFailure.source_offset_overflow` switch branch. The lexer result no
  longer carries a diagnostic by value: use `Lexer.failureDiagnostic()` to
  obtain it and `Lexer.takeWarning()` to consume warnings when lexing directly.
- WDP components are now logical domains, not source modules: `Syntax`,
  `Validation`, `Resource`, `Profile`. `E.Lexer.*` and `E.Parser.*` are gone;
  filter on `E.Syntax.*` for every malformed-input problem. New primaries name
  the failure domain: `E.Syntax.Byte.003`, `Operator.003`, `Numeral.001`,
  `Token.032`, `Concatenation.003`, `Grammar.003`/`031`, `Keyword.003`.
  Compact IDs change accordingly.
- Malformed operators (`a - b`, `a - > b`, `-->`) and incomplete numerals
  (`.`, `-.`) are their own conditions with their own payloads, no longer
  "invalid byte"; the payload names the shape (lone, over-long, spaced) and
  a spaced operator is one diagnostic over the whole `- >`. A stray `>`
  says to write `->`.
- A reserved keyword where a name was needed, or `node`/`edge`/`graph` without
  its `[` list, is `E.Syntax.Keyword.003` with the keyword and context; the
  hint says to quote it.
- Every console hint is derived from the payload: the grammar rule that was
  broken per parse context and token found (attribute list before the operator,
  ports on subgraphs, a second graph, `strict` after the kind, a comma between
  statements, …), "did you mean 'digraph'" for header typos, byte-specific
  advice for stray bytes. The stale milestone-grammar hint is gone.
- Expected sets collapse statement starters and the two edge operators into
  "a statement" and "an edge operator".
- An open `[` list is annotated whenever a token that cannot belong to a list
  is found, not only at end of input.
- End of input inside a scope points at a suspect `}` when one closed a scope
  at a smaller indentation than the line that opened it
  (`Unexpected.suspect`, role `misindented_close`).
- The compact renderer says "byte column".
- The lexer lives in `src/lexer/` (`lexer.zig`, `token.zig`, `scalar.zig`,
  `block.zig`), the first subsystem to take a directory of its own.
- The differential compatibility baseline is Graphviz 16.0.0 (was 15.1.0);
  the BOM, stray-semicolon and numeral-ambiguity behaviours were checked
  against its `grammar.y` and `scan.l`.
- Several annotations on one excerpt line share a single mark row: the
  rightmost label stays inline, the others hang below from a `┬` junction
  and `└────` connector, leftmost lowest so connectors never cross labels.
  Overlapping spans keep one row each.
- A leading UTF-8 byte order mark is skipped, as Graphviz does.

### Added

- Non-ASCII bare identifiers in all ID positions: bytes 0x80–0xFF may start
  or continue an identifier, with exact spelling preserved by both scanners,
  bounded sessions and explicit decoding. No UTF-8 validation, normalization,
  allocation or retained-layout changes. A document's leading BOM is still
  skipped; BOM bytes inside an identifier are preserved. `Lexer.initRaw`
  provides token scanning without document-level BOM handling for decoding.
- `Diagnostic.fix`: a typed, allocation-free repair (span, edit, replacement
  enum, applicability) on every diagnostic whose producer knows the one
  edit that fixes it — operators, keyword quoting, stray tokens, missing
  closers, header typos, `=>`, unterminated constructs and operator
  mismatches. `machine_applicable` fixes may be applied
  unattended; `maybe` fixes are offers. Both renderers print them.
  `Diagnostic` is 80 bytes on the measured native target with the field and
  offset-only spans; see [baselines](https://github.com/AshutoshMahala/dot-parser/blob/v0.3.0/docs/BASELINES.md).
- `W.Syntax.Numeral.033`: numerals running into a letter or second dot
  (`1e3`, `1.2.3`) warn, matching Graphviz, and the parse continues. First
  use of the warning severity.
- `ParseOptions.recovery = .statements` (also fixed and session options):
  after a body syntax error, resynchronize at `;`/`}` and keep reporting
  syntax errors. Still no document, one abort, `invalid_syntax`.
- `measure` / `measureIn`: count-only dry run returning the exact
  `DocumentCapacities` for a source, for arena hints and fixed-pool sizing.
- `Document.rootStatementCount()`; `statementCount()` is documented as
  counting every scope.
- `examples/check_file.zig`: command-line checker with recovery and the
  console renderer.
- Diagnostics regression table (`tests/diagnostics.zig`) and measure
  verification (`tests/measure.zig`).
- A second scanner, `src/lexer/block.zig`: it classifies 64-byte blocks into
  bit masks with vector compares (byte classes, newlines, quotes with
  backslash parity carried across blocks, comment delimiters) and extracts
  tokens from the masks, behind the same resumable interface as the
  byte-at-a-time scanner (now `src/lexer/scalar.zig`). `src/lexer/lexer.zig`
  selects the backend at compile time: the scalar scanner unless a root
  file's `pub const dot_parser_options = .{ .lexer_backend = .block };`
  says otherwise; `dot.lexer.backend` reports the choice, and every bench
  takes `-Dlexer=scalar|block`. Differential tests hold both backends to
  identical tokens, spans, diagnostics, fixes, warnings and resume positions
  on fixtures, every truncation and block shift, random streams and budget
  partitions. The execution contract defines a lexical credit per backend:
  one byte or EOF examination for the scalar scanner; one block
  classification or one bounded advance inside the block for the block
  scanner, whose `source_frontier` moves a block at a time.

### Performance

The [0.3.0 baseline](https://github.com/AshutoshMahala/dot-parser/blob/v0.3.0/docs/BASELINES.md#030-baseline-2026-09-19) compares the
unchanged release implementation with 0.2.0 on the project's standard benchmark
machine: five invocations per revision/backend/fixture, each with two warm-ups
and nine measured rounds. These results replace the intermediate development
figures previously listed here; no timings from the secondary release-preparation
machine are used.

- On the 200,000-statement parse-and-validate fixture, the scalar default takes
  **17.6% less time with growing pools** and **20.6% less with capacity hints**
  than 0.2.0 (12.260 / 10.680 ms, approximately 213 / 244 MiB/s).
- The ordinary scalar fixed session takes about **22% less time** than 0.2.0.
  Empty sibling and nested subgraph fixtures at 100,000 scopes take about
  **31% less time**. These are fixture-specific elapsed-time improvements.
- The native nesting frame falls from **272 to 116 B**; the ordinary scalar
  fixed session from **1,560 to 1,080 B**. The flat fixture still retains
  **34 B/statement**, with unchanged arena backing capacities; these are not
  process-RSS measurements.
- Block scanning remains a workload-dependent choice. Its parse-and-validate
  medians overlap scalar's ranges; its long-identifier lexer fixture takes
  **28% less time** than scalar, while the mixed short-quotes/comments fixture
  takes **59% more time**. It adds **96 B** to native fixed session/driver state.
  Cancellation-enabled session profiles favor block in this run; unmetered,
  non-cancellable and metered-only profiles favor scalar.
- Lexer comparisons normalize the checksum across revisions. Lazy source
  positions move line/column derivation out of parsing; that later work is not
  timed. Non-ASCII-heavy input, recovery, one-credit calls, code size and MCU
  runtime performance are outside this measurement.

### Fixed

- `DocumentStorage` no longer requires three pools while defaulting the rest:
  every pool defaults to empty.

## 0.2.0 — 2026-09-14

Expand the borrowed syntax parser with comments, quoted/numeral identifiers,
basic attributes, edge chains, ports and nested subgraphs, including subgraph
endpoints. Add fixed-storage resumable parsing with optional work metering and
cooperative cancellation. This is an experimental, breaking minor release;
see the [0.2.0 release and migration notes](https://github.com/AshutoshMahala/dot-parser/blob/v0.2.0/docs/RELEASE_0.2.0.md).

### Added and changed

- Support named/anonymous subgraphs as either edge endpoint and in mixed chains,
  including nested endpoint edges. Retain syntax, never eager node-set expansion.
  Breaking API: statement/iterator edges use `EdgeView` with `Endpoint` values;
  chain views use `edgeLinks(chain)` / `edgeLinkCount(chain)`. Node-only raw pools
  retain their record sizes. New `scoped_edges` / `scoped_edge_links` capacities
  isolate generalized storage; node-only prefixes are promoted without copying.
  Endpoint scopes do not add standalone statement entries. Scope records gain a
  subtree boundary; explicit scratch frames now retain suspended outer-edge state.
  Remove `Feature.subgraph_endpoint`; malformed endpoints are syntax errors.
  Preserve operator-order validation, bounded work, cancellation and commit-only
  publication. Add endpoint guide/example, prefix and failure-path tests.

- Support named, anonymous and nested standalone subgraphs using compact scope
  records and iterative parsing/traversal. Preserve all global statements; expose
  direct/recursive scope statements, edges and written node references, plus
  `statements().nextScoped()` for containing-scope context. No semantic name
  merging, defaults, membership indexes or edge-product expansion.
  Breaking API: statement unions gain `.subgraph`; fixed parse/session calls take
  `ParseMemory { document, scratch }`. Reserve `.subgraphs` and explicit
  `FixedParseScratch` nesting frames; no legacy overload is retained.
  Allocator callers may supply a separate `scratch_allocator`. Add `max_nesting`
  and typed depth/scratch/scope-pool capacities; remove the deferred-feature
  boundary for standalone subgraphs. Entry/exit obey work budgets,
  cancellation and commit-only output. Add scope guide, example and benchmark.

- Support raw port suffixes on node statements and all edge/chain endpoints.
  Use compact inline-or-pooled references: 8-byte handles and a separate
  28-byte qualified-occurrence pool, with checked `Document.nodeReference` views.
  Breaking API: `NodeStatement.identifier` becomes `reference`; edge/link
  endpoints are `NodeReference`, not direct ranges. Use the view's `identifier`
  with text/decoding helpers. Fixed callers reserve `ported_references`; allocator
  callers can hint it. No compatibility aliases or attachment resolution.
  Remove `Feature.port_or_compass`; add typed port capacity resources, colon
  expectations, port-component context and related suffix-start locations.
  Suffix scans, grammar transitions and callback dispatch obey existing work
  budgets and cancellation. Update examples, ownership and execution docs.

- Support identifier-only edge chains with whole-chain attributes, preserving
  one source statement and every written operator. Add `.edge_chain` traversal,
  separate chain/link pools, checked link slices and an allocation-free pairwise
  edge iterator. Single-edge records remain unchanged; validation merges both
  forms in source order. Continuation events obey work budgets and cancellation.
  Remove the shipped `Feature.edge_chain` detector; fixed callers reserve
  `edge_chains`/`edge_links` capacity. Exhaustive statement switches must handle
  the new variant; no compatibility shim is retained.

- Add `BoundedSession` and compile-time-configurable `FixedSession`: fixed-pool
  parsing with progress snapshots, commit-only documents, zero-credit yielding,
  idempotent results, and explicit cancel/deinit/reset cleanup. No allocation or
  source copy is introduced; sessions may move between non-overlapping calls.
- Add optional cancellation independently of metering, polled before each scan,
  grammar and dispatch step. Cancellation emits no diagnostic and cannot replace
  an obtained failure or successful commit. `ParseOutcome` gains `.cancelled`
  for session results; one-shot APIs never produce it.
- Consolidate the scanner implementation/tests in `lexer.zig`, selecting its
  public Token/Result/Lexer namespace in `root.zig`; remove the facade-only file
  split. Add the execution guide, bounded example, profile benchmark, and consumed
  freestanding checks for all four execution combinations.

- Specialize ordinary lexer entry to its known trivia state, avoiding the
  initial saved-state dispatch on short tokens. Metered scanners still resume
  their saved state, including when switching from bounded calls to `next()`.
  Add entry-invariant/resumption tests and a `bench-lexer` target covering
  punctuation, trivia, keywords/numerals, quotes/comments and longer IDs.
  This is a targeted speedup; mixed-workload tradeoffs are recorded in baselines.

- Extend private compile-time work metering through grammar transitions and
  normal syntax-event attempts, including begin and commit. Retain lookahead
  across owner dispatch without rescanning; count accepted statements/pairs
  separately from capacity reservations. Preserve terminal cleanup and ordinary
  run-to-completion behavior. Add partition, failure, progress and long-input
  tests; pending-work/audit storage compiles out of the ordinary parser.

- Centralize lexer result construction and use an explicit transient completion
  tag for internal transitions. Reduce generated driver stack usage and improve
  ordinary throughput without changing work-credit accounting or public APIs.

- Replace whole-token lexical loops with shared resumable scanning and a
  private compile-time-metered fixture. Preserve existing tokens, spans and
  diagnostics; latch EOF/failures without rescanning. Add boundary-partition,
  source-examination and long-input tests. Public parsing remains
  run-to-completion; this lexical groundwork did not include grammar/event
  metering or cancellation (grammar/event metering is recorded above).
  Shared-state and ordinary-throughput costs are recorded in the baselines.

- Remove obsolete unsupported-feature entries, the unused missing-element
  diagnostic, forward-compatibility-only enum fallbacks, and unimplemented
  validation outcome placeholders. Diagnostic enums now describe current behavior.
- Remove the diagnostic stability exception during experimental `0.x`; WDP
  conformance and current registry consistency remain tested.

- Parse basic attributes: standalone assignments, graph/node/edge attribute
  statements, and node/single-edge lists. Preserve pair order and duplicates;
  flatten adjacent groups without applying defaults or interpreting values.
- Add attribute/assignment/attribute-statement pools and capacity hints, plus
  `max_attributes` for total key/value pairs. Both storage paths share the
  streaming private event contract and abort without exposing partial documents.
- Reuse existing WDP syntax/capacity identities with appended typed contexts
  and resources.
- Add attribute examples, corpus coverage, truncation/failure tests and fuzzing.
  Record the larger retained records and measured smoke-run performance cost.

- Parse `//`, `/* ... */`, and `#` comments without allocation or retained
  trivia. Behavior and Graphviz differences are documented in
  [Supported DOT syntax](docs/SUPPORTED_SYNTAX.md).
- Add `E.Lexer.Syntax.031` with typed `.unterminated` details for block comments
  and quoted identifiers, and construct-specific rendering at the opener.
- Define sequence numbers and aliases together in `diagnostic.Sequence`;
  registry metadata is derived from those pairs.
- Parse numeral and quoted identifiers, including `+` concatenation, into the
  existing compact ranges. Add allocation-free decoding into caller buffers
  or writers; preserve raw spelling and perform no numeric conversion.
- Report malformed quoted concatenation as `E.Lexer.Syntax.003`.
- Escape non-ASCII/control bytes in console source excerpts and align their
  underlines without Unicode tables. See supported syntax for newline and
  byte-handling policies and the scope of Graphviz verification.

## 0.1.0 — 2026-07-18

First tagged release: an end-to-end DOT subset from bytes to a validated,
borrowed syntax document.

### Language

- Root documents of both kinds: `graph` (exposed as `undigraph`) and
  `digraph`, with optional `strict` and optional bare-ASCII graph names.
- Node statements and single-edge statements with `--`/`->`; statement
  semicolons optional, as in Graphviz.
- Keywords are case-independent and reserved in every position (verified
  against Graphviz 15.1.0).
- Every deferred DOT construct (subgraphs, attributes, edge chains,
  quoted/numeral/HTML/non-ASCII identifiers, comments, ports) is
  recognized and reported as a typed unsupported-feature diagnostic, not a
  generic syntax error. The full table: `docs/SUPPORTED_SYNTAX.md`.

### API

- `parseBorrowed` / `validate` / `parseAndValidate` façade returning
  result structs; documents are borrowed views over caller-owned source.
- Kind-agnostic parsing with validation as a separate policy pass (edge
  operator vs. document kind).
- Fixed-memory path: `parseBorrowedIn` with caller-owned pools and
  compile-time-sized `FixedDocumentStorage`; no allocator, no `deinit`.
- Uniform reporting surface: small outcome values plus caller-owned
  diagnostic sinks (`FixedDiagnosticBag` or bring-your-own); WDP
  structured codes with typed payloads (`docs/OUTCOMES.md`).
- Out-of-the-box console renderer: message-first boxes with annotated
  source excerpts, opt-in ANSI severity colors and verbose WDP identity;
  ASCII style for plain terminals.

### Quality

- Portable static library by default; builds for freestanding targets
  (riscv32, Cortex-M0+) with no OS, filesystem, or network dependency.
- Corpus test suite with per-fixture expectations, fuzz harness with
  determinism checks, runnable examples, and recorded performance
  baselines (`docs/BASELINES.md`).
