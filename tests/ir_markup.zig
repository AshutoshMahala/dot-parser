const std = @import("std");
const dot = @import("dot_parser");
const markup = @import("markup_parser");
const strings = @import("string_processor");
const a = std.testing.allocator;
const expect = std.testing.expect;
const equal = std.testing.expectEqual;
const expectError = std.testing.expectError;
const IR = dot.ir.Lowering(.{});
const Child = markup.Profile(.{ .policy = .{ .mode = .structural, .retention = .{ .partial = true } } });
const Dot = dot.Profile(.{
    .processors = .{ .markup = Child },
    .policy = .{ .retention = .{ .markup = true, .partial = true } },
});
const Source = IR.From(Dot);

fn label(graph: anytype, id: []const u8) !@TypeOf(graph.*).ValueView {
    const node = try graph.nodeView((try graph.findNode(id)).?);
    return node.attribute("label").?.value();
}

test "one retained child per written operand, shared defaults and distinct occurrences" {
    const input = "digraph { node[label=\"a\"+<<b>bee</b>>]; a; b; c[label=<<b>bee</b>>]; d[label=<>] }";
    var parsed = try Source.parse(a, input, .{});
    defer parsed.deinit();
    const graph = parsed.ir().?;
    const entries = parsed.markupResults().?;
    try equal(3, entries.len);
    try expect(parsed.markup.allValid());
    for ([_][]const u8{ "a", "b", "c", "d" }, [_]usize{ 0, 0, 1, 2 }) |id, i| {
        var parts = (try label(graph, id)).parts();
        if (i == 0) try expect(try parsed.lookupMarkup(parts.next().?) == .not_markup);
        const part = parts.next().?;
        const entry = (try parsed.lookupMarkup(part)).retained;
        try expect(entry == &entries[i]);
        try expect(entry.input.bytes.ptr == part.fragment().?.input.bytes.ptr);
        try equal(part.innerSpan().?.start, entry.input.origin);
        var roots = entry.result.parse.document.?.roots();
        if (i == 2) try expect(roots.next() == null) else try std.testing.expectEqualStrings("<b>bee</b>", roots.next().?.raw());
        try expect(parts.next() == null);
    }
}

test "delayed borrowed lookup is live across selection and a closed batch" {
    const D = dot.Profile(.{
        .processors = .{ .markup = Child },
        .policy = .{ .on_error = .fail_fast, .markup = .passthrough, .retention = .{ .markup = true } },
    });
    const S = IR.From(D);
    const input = "graph { a[label=<<a/>>]; label=<<bad>>; b[label=<<b/>>]; c[label=<<c/>>] }";
    var checked = try D.parseAndValidate(a, input, D.DiagnosticSink.discard, .{});
    defer checked.deinit(a);
    const doc = &checked.dot.document.?;
    var graph = try IR.lowerComplete(a, doc, .{ .interpretation = D.interpretation(doc, .{}) });
    defer graph.deinit();
    const labels = try S.bindMarkup(&graph, &checked);
    var first = (try label(&graph, "a")).parts();
    const part = first.next().?;
    var other = (try label(&graph, "b")).parts();
    const next = other.next().?;
    try expect(try labels.lookup(part) == .not_requested);
    try checked.requestMarkup(a, doc.attributes[0].value);
    try checked.requestMarkup(a, doc.assignments[0].value);
    try checked.requestMarkup(a, doc.attributes[1].value);
    try expect(try labels.lookup(part) == .pending);
    try expect(try labels.lookup(next) == .pending);
    try D.processPendingMarkup(a, &checked, D.DiagnosticSink.discard, .{});
    try equal(.parent_error, checked.markup.stop.?);
    try equal(1, checked.pendingMarkup().len);
    try expect((try labels.lookup(part)).retained == &checked.markupResults().?[0]);
    var title = (try graph.scopeView(.root)).attribute("label").?.value().parts();
    try expect(!(try labels.lookup(title.next().?)).retained.result.documentValid());
    try expect(try labels.lookup(next) == .unavailable);
    var last = (try label(&graph, "c")).parts();
    try expect(try labels.lookup(last.next().?) == .not_requested);
    try expectError(error.SelectionClosed, D.processPendingMarkup(a, &checked, D.DiagnosticSink.discard, .{}));
}

test "partial graph uncertainty and child validity are independent" {
    var parsed = try Source.parsePartial(a, "digraph {a[label=<<ok/>>]; bad -> ; b[label=<<b>>]}", .{});
    defer parsed.deinit();
    const graph = parsed.ir().?;
    try equal(.partial, graph.state());
    const node = try graph.nodeView((try graph.findNode("a")).known.?);
    const answer = node.attribute("label");
    var before = answer.unknown.retained.?.value().parts();
    try expect((try parsed.lookupMarkup(before.next().?)).retained.result.documentValid());
    try expect(node.attribute("label") == .unknown);
    const after = try graph.nodeView((try graph.findNode("b")).known.?);
    var parts = after.attribute("label").known.?.value().parts();
    const tree = (try parsed.lookupMarkup(parts.next().?)).retained.result.parse.document.?;
    try expect(!tree.scopeComplete());
    try expect(!parsed.markup.allValid());
}

test "runtime settings reach partial admission and graph interpretation" {
    const D = dot.Profile(.{ .runtime_policy = true, .processors = .{ .markup = Child } });
    const S = IR.From(D);
    const input = "graph { a[label=<<b/>>]; a->b }";
    var denied: std.testing.FailingAllocator = .init(a, .{ .fail_index = 0 });
    try expectError(error.PartialRetentionDisabled, S.parsePartial(denied.allocator(), input, .{}));
    try equal(0, denied.allocations);
    const policy: dot.Policy = .{ .validation = .{ .graph = .{ .treated_as = .auto } }, .retention = .{ .partial = true, .markup = true } };
    var parsed = try S.parse(a, input, .{ .dot = .{ .dot = .{ .policy = policy } } });
    defer parsed.deinit();
    try equal(.generic, parsed.ir().?.kind);
    try equal(1, parsed.markupResults().?.len);
    var partial = try S.parsePartial(a, input, .{ .dot = .{ .dot = .{ .policy = policy } } });
    defer partial.deinit();
    try equal(.complete, partial.ir().?.state());
}

test "composed string processor preserves findings and typed child entries" {
    const D = dot.Profile(.{
        .processors = .{ .markup = Child, .string = strings.Profile(.{}) },
        .policy = .{ .retention = .{ .markup = true }, .attributes = .{ .city = .{ .string = .{ .process = .{ .validation = .{ .equals = .{ .expected = "Seattle", .severity = .err } } } } } } },
    });
    var bag: D.FixedDiagnosticBag(4) = .{};
    var parsed = try IR.From(D).parse(a, "graph { a[label=<<x/>> city=Paris] }", .{ .diagnostics = bag.sink() });
    defer parsed.deinit();
    try equal(1, parsed.string.errors);
    try equal(1, bag.items().len);
    try expect(parsed.markup.allValid());
    var parts = (try label(parsed.ir().?, "a")).parts();
    const child: *const D.Outer.MarkupResult = (try parsed.lookupMarkup(parts.next().?)).retained;
    try expect(child.result.documentValid());
}

test "retention and processing are independent for fixed and runtime policies" {
    const input = "graph { a[label=<<a/>>] }";
    inline for (.{ false, true }) |runtime| {
        const D = dot.Profile(.{ .runtime_policy = runtime, .processors = .{ .markup = Child } });
        const S = IR.From(D);
        var parsed = try S.parse(a, input, .{});
        defer parsed.deinit();
        try expect(parsed.markup.allValid());
        try expect(parsed.markupResults() == null);
        var parts = (try label(parsed.ir().?, "a")).parts();
        try expectError(error.MarkupRetentionDisabled, parsed.lookupMarkup(parts.next().?));
        var checked = try D.parseAndValidate(a, input, D.DiagnosticSink.discard, .{});
        defer checked.deinit(a);
        try expectError(error.MarkupRetentionDisabled, S.bindMarkup(parsed.ir().?, &checked));
        if (runtime) {
            var pass = try S.parse(a, input, .{ .dot = .{ .dot = .{ .policy = .{ .markup = .passthrough, .retention = .{ .markup = true } } } } });
            defer pass.deinit();
            try expect(!pass.markup.requested);
            var values = (try label(pass.ir().?, "a")).parts();
            try expect(try pass.lookupMarkup(values.next().?) == .not_requested);
        }
    }
}

test "fixed graph borrows proactive results and checks source and spans" {
    const input = "graph { a[label=<<a/>>] }";
    var checked = try Dot.parseAndValidate(a, input, Dot.DiagnosticSink.discard, .{});
    defer checked.deinit(a);
    const doc = &checked.dot.document.?;
    const opts = .{ .interpretation = Dot.interpretation(doc, .{}) };
    const bounds = try IR.loweringBounds(doc.capacities(), opts);
    const layout = try IR.loweringLayout(bounds.graph, bounds.scratch);
    const mem = try a.alignedAlloc(u8, .@"16", layout.graph_bytes);
    defer a.free(mem);
    const scratch = try a.alignedAlloc(u8, .@"16", layout.scratch_bytes);
    defer a.free(scratch);
    var lowered = IR.lowerCompleteIn(doc, try layout.bind(mem, scratch), opts);
    const graph = &lowered.graph.?;
    defer graph.deinit();
    const labels = try Source.bindMarkup(graph, &checked);
    var parts = (try label(graph, "a")).parts();
    const part = parts.next().?;
    var invalid = part;
    invalid.selected.written.raw.start = std.math.maxInt(u32);
    try expectError(error.InvalidOperand, labels.lookup(invalid));
    invalid = part;
    invalid.selected.written.inner.len = 0;
    try expectError(error.InvalidOperand, labels.lookup(invalid));
    var copy = input.*;
    var foreign = try Source.parse(a, &copy, .{});
    defer foreign.deinit();
    try expectError(error.SourceMismatch, Source.bindMarkup(foreign.ir().?, &checked));
    try expectError(error.SourceMismatch, foreign.lookupMarkup(part));
    var foreign_parts = (try label(foreign.ir().?, "a")).parts();
    try expectError(error.SourceMismatch, labels.lookup(foreign_parts.next().?));
    var wrong = graph.*;
    wrong.source_info.encoding = .ascii;
    try expectError(error.EncodingMismatch, Source.bindMarkup(&wrong, &checked));
    try expect((try labels.lookup(part)).retained == &checked.markupResults().?[0]);
}

test "strict edge winners and materialized values reuse exact operands, ports stay strings" {
    var parsed = try Source.parse(a, "strict digraph { a:<p>->b[label=<<one/>>]; a->b[label=<<two/>>] }", .{});
    defer parsed.deinit();
    const graph = parsed.ir().?;
    const entries = parsed.markupResults().?;
    try equal(3, entries.len);
    var edges = try graph.edgeIterator(.{});
    defer edges.deinit();
    const edge = (try edges.next()).?;
    var parts = (try edge.attribute("label")).?.value().parts();
    try expect((try parsed.lookupMarkup(parts.next().?)).retained == &entries[2]);
    var port = (try edge.attribute("tailport")).?.value().parts();
    try expect(try parsed.lookupMarkup(port.next().?) == .not_markup);
    var materialized = try graph.materialize(.{});
    defer materialized.deinit();
    var iter = materialized.edgeIterator();
    var values = iter.next().?.attribute("label").?.value().parts();
    try expect((try parsed.lookupMarkup(values.next().?)).retained == &entries[2]);
}

test "child diagnostics in original bytes agree with direct checking in every encoding" {
    const encodings: []const dot.SourceEncoding = &.{ .utf8, .utf16, .utf32 };
    const D = dot.Profile(.{ .source_encodings = encodings, .processors = .{ .markup = Child }, .policy = .{ .retention = .{ .markup = true } } });
    const S = dot.ir.Lowering(.{ .source_encodings = encodings }).From(D);
    const input = "graph { a[label=<<b>txt</wrong>>]; b[label=<&amp >] }";
    inline for (.{ .utf8, .utf16le, .utf16be, .utf32le, .utf32be }) |actual| {
        const width = dot.encoding.Reader(actual).width;
        var bytes: [input.len * width]u8 = @splat(0);
        for (input, 0..) |byte, i| bytes[i * width + (if (actual == .utf16be or actual == .utf32be) width - 1 else 0)] = byte;
        var direct_bag: D.FixedDiagnosticBag(8) = .{};
        var bag: D.FixedDiagnosticBag(8) = .{};
        var direct = try D.parseAndValidate(a, &bytes, direct_bag.sink(), .{ .encoding = actual });
        defer direct.deinit(a);
        var parsed = try S.parse(a, &bytes, .{ .diagnostics = bag.sink(), .dot = .{ .encoding = actual } });
        defer parsed.deinit();
        try expect(!parsed.markup.allValid());
        var parts = (try label(parsed.ir().?, "a")).parts();
        const part = parts.next().?;
        const child = (try parsed.lookupMarkup(part)).retained;
        try equal(actual, part.encoding());
        try equal("graph { a[label=<".len * width, child.input.origin);
        try expect(!child.result.documentValid());
        try expect(bag.items().len >= 2);
        try expect(bag.items()[0].markup.related != null);
        try expect(bag.items()[bag.items().len - 1].markup.fix != null);
        try std.testing.expectEqualDeep(direct_bag.items(), bag.items());
    }
}

fn allocationProbe(allocator: std.mem.Allocator) !void {
    const input = "graph { a[label=<<x/>>]; b[label=<<y/>>] }";
    var result = try Source.parse(allocator, input, .{});
    defer result.deinit();
    if (result.ir() == null) return error.OutOfMemory;
    try equal(2, result.markupResults().?.len);
}

test "ownership survives input rejection, parser stop, lowering failure and allocator failures" {
    const input = "graph { a[label=<<bad>>]; b[label=<<later/>>] }";
    const D = dot.Profile(.{ .processors = .{ .markup = Child }, .policy = .{ .on_error = .fail_fast, .retention = .{ .markup = true } } });
    var stopped = try IR.From(D).parse(a, input, .{});
    defer stopped.deinit();
    try expect(stopped.ir() == null);
    try equal(.parent_error, stopped.markup.stop.?);
    try equal(1, stopped.markupResults().?.len);
    var rejected = try Source.parse(a, "graph {a[label=<<tree/>>]; x -- ;}", .{});
    defer rejected.deinit();
    try expect(rejected.ir() == null);
    try expect(rejected.markupResults().?[0].result.documentValid());
    try expectError(error.WorkLimit, Source.parse(a, input, .{ .lowering = .{ .limits = .{ .max_work = 0 } } }));
    try @import("allocation_failures.zig").check(a, allocationProbe, .{});
}

test "plain and string-only From honor their own DOT profile" {
    const P = dot.Profile(.{ .policy = .{ .validation = .{ .graph = .{ .treated_as = .generic } } } });
    var graph = try IR.From(P).parse(a, "graph {a -> b}", .{});
    defer graph.deinit();
    try equal(.generic, graph.ir().?.kind);
    try expect(@TypeOf(graph) == IR.ParseResult);
    const D = dot.Profile(.{ .processors = .{ .string = strings.Profile(.{}) }, .policy = .{ .string = .{ .process = .{ .validation = .{ .equals = .{ .expected = "target", .severity = .err } } } }, .retention = .{ .partial = true } } });
    var string_only = try IR.From(D).parsePartial(a, "graph {a;}", .{});
    defer string_only.deinit();
    try equal(.complete, string_only.ir().?.state());
    try equal(0, string_only.string.errors);
}

test "one-shot calls preserve parser and lowering polls, cancellation and exact session work" {
    const Counter = struct {
        polls: u64 = 0,
        cancel_at: u64 = std.math.maxInt(u64),
        fn requested(ctx: ?*anyopaque) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.polls += 1;
            return self.polls >= self.cancel_at;
        }
        fn hook(self: *@This()) dot.Cancellation {
            return .{ .context = self, .is_requested = requested };
        }
    };
    const D = dot.Profile(.{
        .processors = .{ .markup = Child },
        .policy = .{ .retention = .{ .markup = true }, .execution = .{ .cancellation = true } },
    });
    const L = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true, .cancellation = true } } });
    const S = L.From(D);
    const input = "digraph {a[label=<<b>x</b>>]; a -> {b;c}}";
    var polls: Counter = .{};
    const dot_opts: D.CheckOptions = .{ .dot = .{ .cancellation = polls.hook() } };
    var direct = try D.parseAndValidate(a, input, D.DiagnosticSink.discard, dot_opts);
    defer direct.deinit(a);
    const before_lowering = polls.polls;
    const doc = &direct.dot.document.?;
    const opts = .{ .interpretation = D.interpretation(doc, .{}), .cancellation = polls.hook() };
    var lowered = try L.lowerComplete(a, doc, opts);
    defer lowered.deinit();
    const total = polls.polls;
    try expect(before_lowering > 0 and total > before_lowering);
    var session = try L.loweringSession(a, doc, .{ .interpretation = opts.interpretation });
    defer session.deinit();
    const work = while (true) {
        const progress = session.advance(1);
        try expect(progress.work_used <= 1);
        if (progress.outcome) |outcome| {
            try expect(outcome == .success);
            break progress.total_work;
        }
    };
    polls = .{};
    var options: S.Options = .{ .dot = dot_opts, .lowering = .{ .limits = .{ .max_work = work }, .cancellation = polls.hook() } };
    var parsed = try S.parse(a, input, options);
    defer parsed.deinit();
    const labels = try S.bindMarkup(parsed.ir().?, &direct);
    var parts = (try label(parsed.ir().?, "a")).parts();
    const part = parts.next().?;
    try equal((try labels.lookup(part)).retained.envelope, (try parsed.lookupMarkup(part)).retained.envelope);
    try equal(total, polls.polls);
    polls = .{ .cancel_at = 1 };
    var stopped = try S.parse(a, input, options);
    defer stopped.deinit();
    try equal(.cancelled, stopped.checking.outcome);
    try expect(stopped.ir() == null);
    polls = .{ .cancel_at = before_lowering + 1 };
    try expectError(error.Cancelled, S.parse(a, input, options));
    polls = .{};
    options.lowering.limits.?.max_work = work - 1;
    try expectError(error.WorkLimit, S.parse(a, input, options));
}

test "custom results move once with no tree requirement or hidden processing" {
    const Counts = struct { calls: usize = 0, frees: usize = 0 };
    const Processor = struct {
        pub const Policies = Child.Policies;
        pub const Options = Child.Options;
        pub const Diagnostic = Child.Diagnostic;
        pub const DiagnosticSink = Child.DiagnosticSink;
        pub const InputError = Child.InputError;
        pub const Workspace = Child.Workspace;
        pub const ParseResources = struct { counts: ?*Counts = null };
        pub const CheckResult = struct {
            origin: u32,
            counts: *Counts,
            has_errors: bool = false,
            pub fn documentValid(_: @This()) bool {
                return true;
            }
            pub fn stopped(_: @This()) bool {
                return false;
            }
            pub fn deinit(self: *@This()) void {
                self.counts.frees += 1;
            }
        };
        pub const Prepared = struct {
            pub fn initWorkspace(_: @This(), allocator: std.mem.Allocator, _: ParseResources) Workspace {
                return Child.prepare(.{}).initWorkspace(allocator, .{});
            }
            pub fn parseAndValidate(_: @This(), _: std.mem.Allocator, input: markup.Fragment, _: DiagnosticSink, resources: ParseResources) InputError!CheckResult {
                const counts = resources.counts.?;
                counts.calls += 1;
                return .{ .origin = input.origin, .counts = counts };
            }
        };
        pub fn prepare(_: Options) Prepared {
            return .{};
        }
    };
    const D = dot.Profile(.{ .processors = .{ .markup = Processor }, .policy = .{ .retention = .{ .markup = true } } });
    const S = IR.From(D);
    var counts: Counts = .{};
    const opts: S.Options = .{ .dot = .{ .markup_resources = .{ .counts = &counts } } };
    const input = "graph {node[label=<<shared/>>]; a; b; c}";
    {
        var result = try S.parse(a, input, opts);
        defer result.deinit();
        var nodes = result.ir().?.nodeIterator();
        while (nodes.next()) |node| {
            var parts = node.attribute("label").?.value().parts();
            const part = parts.next().?;
            try equal(part.innerSpan().?.start, (try result.lookupMarkup(part)).retained.result.origin);
        }
        try equal(1, counts.calls);
        try equal(0, counts.frees);
    }
    try equal(1, counts.frees);
    try expectError(error.WorkLimit, S.parse(a, input, .{ .dot = opts.dot, .lowering = .{ .limits = .{ .max_work = 0 } } }));
    try equal(2, counts.calls);
    try equal(2, counts.frees);
}

test "retained child from a skipped statement cannot restore a missing node" {
    const input = "graph { failed[label=<<lost/>> invalid=]; kept[label=<<ok/>>] }";
    var parsed = try Source.parsePartial(a, input, .{});
    defer parsed.deinit();
    const graph = parsed.ir().?;
    try expect((try graph.findNode("failed")) == .unknown);
    const entries = parsed.markupResults().?;
    try equal(2, entries.len);
    try std.testing.expectEqualStrings("<lost/>", entries[0].input.bytes);
    const kept = try graph.nodeView((try graph.findNode("kept")).known.?);
    var parts = kept.attribute("label").known.?.value().parts();
    const part = parts.next().?;
    try expect((try parsed.lookupMarkup(part)).retained == &entries[1]);
    var checked = try Dot.parseAndValidate(a, input, Dot.DiagnosticSink.discard, .{});
    defer checked.deinit(a);
    const borrowed = try Source.bindMarkup(graph, &checked);
    try expect((try borrowed.lookup(part)).retained == &checked.markupResults().?[1]);
}

test "merged selection of graph and node labels agrees with proactive checking" {
    const D = dot.Profile(.{ .processors = .{ .markup = Child }, .policy = .{ .markup = .passthrough, .retention = .{ .markup = true } } });
    const S = IR.From(D);
    const input = "graph {label=<<title/>>; node[label=<<shared/>>]; a; label=<<final/>>; b[label=<<b/>>]}";
    var proactive = try Source.parse(a, input, .{});
    defer proactive.deinit();
    var checked = try D.parseAndValidate(a, input, D.DiagnosticSink.discard, .{});
    defer checked.deinit(a);
    const graph = proactive.ir().?;
    const labels = try S.bindMarkup(graph, &checked);
    const doc = &checked.dot.document.?;
    var attrs = doc.attributes;
    var assignments = doc.assignments;
    while (attrs.len != 0 or assignments.len != 0) {
        const pool = if (assignments.len == 0 or (attrs.len != 0 and attrs[0].key.start < assignments[0].key.start))
            &attrs
        else
            &assignments;
        const pair = pool.*[0];
        pool.* = pool.*[1..];
        if (std.mem.eql(u8, doc.text(pair.key), "label")) try checked.requestMarkup(a, pair.value);
    }
    try D.processPendingMarkup(a, &checked, D.DiagnosticSink.discard, .{});
    try equal(0, checked.pendingMarkup().len);
    try equal(4, checked.markupResults().?.len);
    for (proactive.markupResults().?, checked.markupResults().?) |left, right| {
        try equal(left.envelope, right.envelope);
        try equal(left.result.documentValid(), right.result.documentValid());
    }
    var title = (try graph.scopeView(.root)).attribute("label").?.value().parts();
    try expect((try labels.lookup(title.next().?)).retained == &checked.markupResults().?[2]);
}
