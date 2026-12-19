const std = @import("std");
const dot = @import("dot_parser");
const markup = @import("markup_parser");
const a = std.testing.allocator;
const expect = std.testing.expect;
const equal = std.testing.expectEqual;
const bytes = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true, .cancellation = true } } });
const Child = markup.Profile(.{ .ports = true, .policy = .{ .retention = .{ .partial = true } } });
const Dot = dot.Profile(.{
    .processors = .{ .markup = Child },
    .policy = .{ .retention = .{ .markup = true, .partial = true } },
});
const Source = IR.From(Dot);
const sample =
    \\digraph {
    \\    a:output -> b;
    \\    a [label=<<TABLE><TR><TD PORT="Output">Send</TD></TR></TABLE>>];
    \\}
;

test "late label, typed target, original coordinates and one-credit steps" {
    var result = try Source.parse(a, sample, .{});
    defer result.deinit();
    var edges = try result.ir().?.edgeIterator(.{});
    defer edges.deinit();
    const edge = (try edges.next()).?;
    const resolved = try result.resolveTailPort(edge, .{});
    const target = resolved.resolved;
    try bytes("Output", target.nameSpan().slice(sample));
    try bytes("\"Output\"", target.declaration().attribute().rawValue());
    try bytes("<TD PORT=\"Output\">Send</TD>", target.declaration().element().raw());
    try expect((try result.resolveHeadPort(edge, .{})) == .absent);
    var session = try Source.resolvePortSession(&result, edge, .tail, .{});
    defer session.deinit();
    while (true) {
        const p = session.advance(1);
        try equal(1, p.work_used);
        if (p.outcome) |o| {
            try equal(target.nameSpan(), o.success.resolved.nameSpan());
            break;
        }
    }
}

const label = "<<TABLE><TR><TD PORT=\"n\">x</TD></TR></TABLE>>";
const Case = struct {
    request: []const u8 = "n",
    value: []const u8 = label,
    shape: []const u8 = "box",
    answer: std.meta.Tag(Source.PortBinding),
    reason: ?Source.PortBinding.Reason = null,
    candidate: bool = false,
};

test "Graphviz eligibility is independent of global validity, compass recognition and discarded diagnostics" {
    for ([_]Case{
        .{ .answer = .resolved },
        .{ .request = "N", .answer = .resolved },
        .{ .request = "\"n:z\":s", .answer = .resolved },
        .{ .request = "<n>", .answer = .resolved },
        .{ .request = "n:ne", .answer = .resolved },
        .{ .request = "s:ne", .answer = .missing },
        .{ .request = "s", .answer = .compass },
        .{ .request = "S", .answer = .missing },
        .{ .request = "\"\"", .answer = .absent },
        .{ .request = "\":n\"", .answer = .unknown, .reason = .unsupported_form },
        .{ .request = "\"a&b\"", .value = "<<table port=\"A&amp;B\"><tr><td>x</td></tr></table>>", .answer = .resolved },
        .{ .request = "\"a&b\"", .value = "<<TABLE PORT=\"a&#38;b\"><TR><TD>x</TD></TR></TABLE>>", .answer = .resolved },
        .{ .request = "\"a b\"", .value = "<<TABLE PORT=\"a\tb\"><TR><TD>x</TD></TR></TABLE>>", .answer = .resolved },
        .{ .request = "\"a b\"", .value = "<<TABLE PORT=\" a b \"><TR><TD>x</TD></TR></TABLE>>", .answer = .missing },
        .{ .request = "\"Ä\"", .value = "<<TABLE PORT=\"ä\"><TR><TD>x</TD></TR></TABLE>>", .answer = .missing },
        .{ .request = "\"a&amp;b\"", .value = "<<TABLE PORT=\"a&amp;b\"><TR><TD>x</TD></TR></TABLE>>", .answer = .missing },
        .{ .value = label ++ " + \"\"", .answer = .compass },
        .{ .value = label ++ " + " ++ label, .answer = .compass },
        .{ .value = "\"x\" + " ++ label, .answer = .compass },
        .{ .value = "\"n\"", .answer = .compass },
        .{ .value = "<>", .answer = .compass },
        .{ .shape = "record", .answer = .unknown, .reason = .unsupported_label },
        .{ .shape = "Mrecord", .answer = .unknown, .reason = .unsupported_label },
        .{ .shape = "RECORD", .answer = .resolved },
        .{ .value = "<<TABLE><TD PORT=\"n\">x</TD></TABLE>>", .answer = .unknown, .reason = .rejected_label, .candidate = true },
        .{ .value = "<<TABLE><TR><TD PORT=\"n\"><FOO/></TD></TR></TABLE>>", .answer = .unknown, .reason = .rejected_label, .candidate = true },
        .{ .value = "<<TABLE><TR><TD PORT=\"n\" PORT=\"q\">x</TD></TR></TABLE>>", .answer = .unknown, .reason = .rejected_label, .candidate = true },
        .{ .value = "<<TABLE><TR><TD PORT=\"n\" port=\"q\">x</TD></TR></TABLE>>", .answer = .unknown, .reason = .incomplete_label, .candidate = true },
        .{ .value = "<<TABLE BOGUS=\"1\" BORDER=\"abc\"><TR><TD PORT=\"n\">x</TD></TR></TABLE>>", .answer = .resolved },
        .{ .value = "<<TABLE>oops<TR><TD PORT=\"n\">x</TD></TR></TABLE>>", .answer = .resolved },
        .{ .value = "<<TABLE><TR><TD PORT=\"n\">x>", .answer = .unknown, .reason = .incomplete_label, .candidate = true },
        .{ .value = "<<TABLE PORT=\"n\"><TR><TD PORT=\"N\">x</TD></TR></TABLE>>", .answer = .ambiguous },
        .{ .value = "<<TABLE><TR><TD PORT=\"n\">x</TD><TD PORT=\"N\">y</TD></TR></TABLE>>", .answer = .ambiguous },
    }) |case| {
        const input = try std.fmt.allocPrint(a, "digraph {{ a:{s}->b; a[shape={s} label={s}] }}", .{ case.request, case.shape, case.value });
        defer a.free(input);
        errdefer std.debug.print("failed for {s}\n", .{input});
        var result = try Source.parse(a, input, .{});
        defer result.deinit();
        var edges = try (result.ir() orelse return error.GraphUnavailable).edgeIterator(.{});
        defer edges.deinit();
        const answer = try result.resolveTailPort((try edges.next()).?, .{});
        try equal(case.answer, std.meta.activeTag(answer));
        if (case.reason) |why| {
            const unknown: Source.PortBinding.Unknown = answer.unknown;
            try equal(why, unknown.reason);
            try equal(case.candidate, unknown.retained != null);
        }
    }
}

test "port lookup uses the logical name and preserves the effective value form" {
    const input =
        \\digraph {
        \\    a [label=<<TABLE><TR><TD PORT="42">cell</TD></TR></TABLE>>];
        \\    a:42 -> b;
        \\    a:<42> -> c;
        \\    a -> d [tailport="42"];
        \\    a -> e [tailport=<42>];
        \\    a -> f [tailport="" + <42>];
        \\}
    ;
    var result = try Source.parse(a, input, .{});
    defer result.deinit();
    var edges = try result.ir().?.edgeIterator(.{});
    defer edges.deinit();
    for ([_]dot.ir.ValueKind{ .string, .string, .string, .markup, .concatenation }) |kind| {
        const edge = (try edges.next()).?;
        const value = (try edge.attribute("tailport")).?.value();
        try equal(kind, value.kind());
        if (kind == .string)
            try equal(42, try value.read(u8))
        else
            try expectError(error.UnsupportedValueForm, value.read(u8));
        const binding = try result.resolveTailPort(edge, .{});
        try bytes("42", binding.resolved.nameSpan().slice(input));
    }
    try expect((try edges.next()) == null);
}

test "effective winners, strict reversal, folded attributes and adjacency" {
    const input = "strict graph {node[label=" ++ label ++ "];a:p--b:q;b:r--a:n; b[label=<<TABLE PORT=\"r\"><TR><TD>y</TD></TR></TABLE>>];}";
    var result = try Source.parse(a, input, .{});
    defer result.deinit();
    const graph = result.ir().?;
    var edges = try graph.edgeIterator(.{});
    defer edges.deinit();
    const first = (try edges.next()).?;
    const tail = (try result.resolveTailPort(first, .{})).resolved;
    const head = (try result.resolveHeadPort(first, .{})).resolved;
    try bytes("n", tail.nameSpan().slice(input));
    try bytes("r", head.nameSpan().slice(input));
    inline for (.{ .none, .all }) |direction| {
        var materialized = try graph.materialize(.{ .attributes = true, .adjacency = direction });
        defer materialized.deinit();
        var it = materialized.edgeIterator();
        const edge = it.next().?;
        try equal(tail.nameSpan(), (try result.resolveTailPort(edge, .{})).resolved.nameSpan());
        try equal(head.nameSpan(), (try result.resolveHeadPort(edge, .{})).resolved.nameSpan());
    }
}

test "explicit updates, loops, chains, set endpoints and inherited labels" {
    const input = "digraph {node[label=" ++ label ++ "];edge[headport=n];a:p->a[tailport=n];a-> {b;c} ->d[tailport=n];a:n->f[tailport=\"\"];}";
    var result = try Source.parse(a, input, .{});
    defer result.deinit();
    var edges = try result.ir().?.edgeIterator(.{});
    defer edges.deinit();
    var count: u32 = 0;
    while (try edges.next()) |edge| {
        const answer = try result.resolveTailPort(edge, .{});
        if (count == 5) try expect(answer == .absent) else try expect(answer == .resolved);
        try expect((try result.resolveHeadPort(edge, .{})) == .resolved);
        count += 1;
    }
    try equal(6, count);
}

test "partial uncertainty keeps provisional targets in streams and folded snapshots" {
    const input = "strict graph {a[label=" ++ label ++ "];a:n--b;bad -- ;}";
    var result = try Source.parsePartial(a, input, .{});
    defer result.deinit();
    const graph = result.ir().?;
    var edges = try graph.edgeIterator(.{});
    defer edges.deinit();
    var materialized = try graph.materialize(.{ .attributes = true, .adjacency = .all });
    defer materialized.deinit();
    var it = materialized.edgeIterator();
    inline for (.{ (try edges.next()).?, it.next().? }) |edge| {
        const why = (try result.resolveTailPort(edge, .{})).unknown;
        try equal(.orientation, why.reason);
        try expect(why.uncertainty != null);
        try bytes("n", why.retained.?.nameSpan().slice(input));
    }
}

test "deferred label processing captures actual reader settings and consults the live owner" {
    const D = dot.Profile(.{ .processors = .{ .markup = markup.Profile(.{ .ports = true, .runtime_policy = true }) }, .policy = .{ .markup = .passthrough, .retention = .{ .markup = true } } });
    const S = IR.From(D);
    const input = "digraph {a[label=<<TABLE PORT=\"&copy;\"><TR><TD>x</TD></TR></TABLE>>];a:\"©\"->b;}";
    var checked = try D.parseAndValidate(a, input, D.DiagnosticSink.discard, .{});
    defer checked.deinit(a);
    const doc = &checked.dot.document.?;
    var graph = try IR.lowerComplete(a, doc, .{ .interpretation = D.interpretation(doc, .{}) });
    defer graph.deinit();
    const labels = try S.bindMarkup(&graph, &checked);
    var edges = try graph.edgeIterator(.{});
    defer edges.deinit();
    const edge = (try edges.next()).?;
    const initial: S.PortBinding.Unknown = (try labels.resolveTailPort(edge, .{})).unknown;
    const reason: Source.PortBinding.Reason = initial.reason;
    try equal(.not_requested, reason);
    try checked.requestMarkup(a, doc.attributes[0].value);
    try equal(.pending, (try labels.resolveTailPort(edge, .{})).unknown.reason);
    try D.processPendingMarkup(a, &checked, D.DiagnosticSink.discard, .{ .markup = .{ .policy = .{ .validation = .{ .references = .{ .catalog = .graphviz, .severity = .err } } } } });
    const answer = try labels.resolveTailPort(edge, .{});
    try bytes("&copy;", answer.resolved.nameSpan().slice(input));
    var op = try S.resolvePortSession(&labels, edge, .tail, .{});
    defer op.deinit();
    try equal(answer.resolved.nameSpan(), op.run().outcome.?.success.resolved.nameSpan());
}

test "native byte offsets and logical reference decoding in both byte orders" {
    const encodings: []const dot.SourceEncoding = &.{ .utf8, .utf16, .utf32 };
    const D = dot.Profile(.{ .source_encodings = encodings, .processors = .{ .markup = Child }, .policy = .{ .retention = .{ .markup = true } } });
    const S = dot.ir.Lowering(.{ .source_encodings = encodings }).From(D);
    const input = "digraph {a:\"A&B\"->b;a[label=<<TABLE PORT=\"a&amp;b\"><TR><TD>x</TD></TR></TABLE>>]}";
    inline for (.{ .utf8, .utf16le, .utf16be, .utf32le, .utf32be }) |actual| {
        const width = dot.encoding.Reader(actual).width;
        const bom = switch (actual) {
            .utf8 => "\xef\xbb\xbf",
            .utf16le => "\xff\xfe",
            .utf16be => "\xfe\xff",
            .utf32le => "\xff\xfe\x00\x00",
            .utf32be => "\x00\x00\xfe\xff",
            else => unreachable,
        };
        var raw: [input.len * width + bom.len]u8 = @splat(0);
        @memcpy(raw[0..bom.len], bom);
        for (input, 0..) |byte, i| raw[bom.len + i * width + (if (actual == .utf16be or actual == .utf32be) width - 1 else 0)] = byte;
        var result = try S.parse(a, &raw, .{});
        defer result.deinit();
        var edges = try result.ir().?.edgeIterator(.{});
        defer edges.deinit();
        const target = (try result.resolveTailPort((try edges.next()).?, .{})).resolved;
        try equal(bom.len + std.mem.indexOf(u8, input, "a&amp;b").? * width, target.nameSpan().start);
        try equal(7 * width, target.nameSpan().len);
    }
}

const Slots = struct {
    pub const Policies = Child.Policies;
    pub const Options = Child.Options;
    pub const Diagnostic = Child.Diagnostic;
    pub const DiagnosticSink = Child.DiagnosticSink;
    pub const InputError = Child.InputError;
    pub const Workspace = Child.Workspace;
    pub const ParseResources = struct {};
    pub const CheckResult = struct {
        len: u32,
        has_errors: bool = false,
        pub fn documentValid(_: @This()) bool {
            return true;
        }
        pub fn stopped(_: @This()) bool {
            return false;
        }
        pub fn deinit(_: *@This()) void {}
    };
    pub const Prepared = struct {
        pub fn initWorkspace(_: @This(), allocator: std.mem.Allocator, _: ParseResources) Workspace {
            return Child.prepare(.{}).initWorkspace(allocator, .{});
        }
        pub fn parseAndValidate(_: @This(), _: std.mem.Allocator, input: markup.Fragment, _: DiagnosticSink, _: ParseResources) InputError!CheckResult {
            return .{ .len = @intCast(input.bytes.len) };
        }
    };
    pub fn prepare(_: Options) Prepared {
        return .{};
    }
    // Each raw fragment declares one slot. Special spellings let the tests
    // exercise rejected provider contracts without manufacturing an IR.
    pub const PortProvider = struct {
        pub const comparison = .case_sensitive;
        pub const accepts_concatenation = true;
        pub const Context = void;
        pub const Declaration = struct { slot: u32 };
        pub const Cursor = struct {
            raw: []const u8,
            count: u32 = 0,
            pub fn step(self: *@This()) dot.processor.PortStep {
                self.count += 1;
                if (self.count == 1) return .pending;
                if (self.count > 2 and !(self.count == 3 and std.mem.eql(u8, self.raw, "overlap"))) return .{ .end = .available };
                return .{ .declaration = .{ .id = if (std.mem.eql(u8, self.raw, "badid")) 1 else 0, .name = .{ .start = 0, .len = if (std.mem.eql(u8, self.raw, "badspan")) std.math.maxInt(u32) else @intCast(self.raw.len) } } };
            }
        };
        pub fn init(_: *const CheckResult, input: dot.processor.Fragment, _: Context) Cursor {
            return .{ .raw = input.bytes };
        }
        pub fn declaration(_: *const CheckResult, id: u32) ?Declaration {
            return if (id == 0) .{ .slot = id } else null;
        }
        pub fn Reader(comptime actual: dot.encoding.Actual) type {
            return dot.logical.Reader(actual);
        }
        pub fn reader(comptime actual: dot.encoding.Actual, name: dot.processor.Fragment, _: Context) dot.processor.Fragment.Error!Reader(actual) {
            if (std.mem.eql(u8, name.bytes, "reject")) return error.InvalidFragment;
            return Reader(actual).init(name);
        }
    };
};

test "custom provider reads multiple original operands and rejects invalid contracts" {
    const D = dot.Profile(.{ .processors = .{ .markup = Slots }, .policy = .{ .retention = .{ .markup = true } } });
    const S = IR.From(D);
    const input = "digraph {a:p->b; a[label=\"p\" + <P> + /*gap*/ <p> + <p>];b:p->c;b[label=<P>];}";
    var result = try S.parse(a, input, .{});
    defer result.deinit();
    var edges = try result.ir().?.edgeIterator(.{});
    defer edges.deinit();
    const edge = (try edges.next()).?;
    var matches = try result.portMatches(edge, .tail, .{});
    defer matches.deinit();
    const first = (try matches.next()).?;
    const second = (try matches.next()).?;
    try equal(0, first.declaration().slot);
    try bytes("<p>", first.envelope().slice(input));
    try expect(first.nameSpan().start < second.nameSpan().start);
    try expect(matches.binding() == null);
    try expect(try matches.next() == null);
    try equal(first.nameSpan(), matches.binding().?.ambiguous.first.nameSpan());
    try equal(second.nameSpan(), (try result.resolveTailPort(edge, .{})).ambiguous.second.nameSpan());
    try expect((try result.resolveTailPort((try edges.next()).?, .{})) == .missing);
    for ([_][]const u8{ "badid", "badspan", "overlap", "reject" }) |bad| {
        const raw = try std.fmt.allocPrint(a, "digraph {{ a:p->b; a[label=<{s}>] }}", .{bad});
        defer a.free(raw);
        var parsed = try S.parse(a, raw, .{});
        defer parsed.deinit();
        var it = try parsed.ir().?.edgeIterator(.{});
        defer it.deinit();
        try expectError(error.InvalidPortProvider, parsed.resolveTailPort((try it.next()).?, .{}));
    }
    var invalid = try S.parse(a, "digraph {a:p->b; a[label=<p>+<x\xff>]}", .{});
    defer invalid.deinit();
    var it = try invalid.ir().?.edgeIterator(.{});
    defer it.deinit();
    const why = (try invalid.resolveTailPort((try it.next()).?, .{})).unknown;
    try equal(.unreadable_name, why.reason);
    try expect(why.retained != null);
}

test "runtime validation coverage, policy overrides and independent port eligibility" {
    const D = dot.Profile(.{ .processors = .{ .markup = markup.Profile(.{ .ports = true, .runtime_policy = true }) }, .policy = .{ .retention = .{ .markup = true } } });
    const S = IR.From(D);
    const wrong = "digraph {a:n->b;a[label=<<TABLE><TD PORT=\"n\">x</TD></TABLE>>]}";
    for ([_]struct { source: []const u8, policy: markup.Policy, reason: []const u8 }{
        .{ .source = wrong, .policy = .{ .validation = .{ .graphviz = .{ .invalid_content = .warning } } }, .reason = "rejected_label" },
        .{ .source = wrong, .policy = .{ .on_error = .fail_fast }, .reason = "rejected_label" },
        .{ .source = wrong, .policy = .{ .validation = .{ .graphviz = .{ .invalid_content = .off } } }, .reason = "incomplete_label" },
        .{ .source = sample, .policy = .{ .validation = .{ .duplicate_attribute = .off } }, .reason = "incomplete_label" },
        .{ .source = sample, .policy = .{ .mode = .structural }, .reason = "unsupported_label" },
        .{ .source = "digraph {a:n->b;a[label=<<TABLE BORDER=\"no\"><TR><TD PORT=\"n\">x</TD></TR></TABLE>>]}", .policy = .{ .on_error = .fail_fast }, .reason = "incomplete_label" },
    }) |case| {
        var bag: D.FixedDiagnosticBag(8) = .{};
        var result = try S.parse(a, case.source, .{ .diagnostics = bag.sink(), .dot = .{ .markup = .{ .policy = case.policy } } });
        defer result.deinit();
        var it = try result.ir().?.edgeIterator(.{});
        defer it.deinit();
        const answer = try result.resolveTailPort((try it.next()).?, .{});
        try bytes(case.reason, @tagName(answer.unknown.reason));
        if (case.policy.validation.graphviz.invalid_content == .warning) {
            try expect(result.markup.allValid());
            try expect(bag.items().len > 0);
        }
    }
}

test "one budget for all matches, exact limit, latching and cancellation at every step" {
    const raw = "digraph {a:\"a\" /* between parts */ + \"&B\" -> b; a[label=<<TABLE PORT=\"A&#38;b\"><TR><TD PORT=\"a&amp;B\">z</TD></TR></TABLE>>]}";
    var result = try Source.parse(a, raw, .{});
    defer result.deinit();
    var edges = try result.ir().?.edgeIterator(.{});
    defer edges.deinit();
    const edge = (try edges.next()).?;
    var full = try Source.resolvePortSession(&result, edge, .tail, .{});
    defer full.deinit();
    const report = full.run();
    const expected = report.outcome.?.success.ambiguous;
    const exact: dot.ir.Limits = .{ .max_pairs = 0, .max_bytes = 0, .max_work = report.total_work };
    try equal(expected.first.nameSpan(), (try result.resolveTailPort(edge, .{ .limits = exact })).ambiguous.first.nameSpan());
    var limits = exact;
    limits.max_work -= 1;
    try expectError(error.WorkLimit, result.resolveTailPort(edge, .{ .limits = limits }));
    var short = try result.portMatches(edge, .tail, .{ .limits = limits });
    defer short.deinit();
    try expect(try short.next() != null);
    try expect(try short.next() != null);
    try expectError(error.WorkLimit, short.next());
    try expectError(error.WorkLimit, short.next());
    try expect(short.binding() == null);

    var matches = try Source.portMatchesSession(&result, edge, .tail, .{ .limits = exact });
    defer matches.deinit();
    var total: u64 = 0;
    var yielded: u32 = 0;
    while (true) {
        const zero = matches.advance(0);
        try expect(zero.work_used == 0 and zero.target == null);
        const grant: u32 = if (total % 2 == 0) 1 else 7;
        const p = matches.advance(grant);
        try expect(p.work_used <= grant);
        total += p.work_used;
        try equal(total, p.total_work);
        if (p.target) |item| {
            try expect(p.outcome == null);
            try equal(if (yielded == 0) expected.first.nameSpan() else expected.second.nameSpan(), item.nameSpan());
            yielded += 1;
        }
        if (p.outcome) |o| {
            try equal(expected.second.nameSpan(), o.success.ambiguous.second.nameSpan());
            break;
        }
    }
    try equal(2, yielded);
    try equal(report.total_work, total);
    try equal(0, matches.advance(1).work_used);
    const Stop = struct {
        left: u64,
        fn poll(ctx: ?*anyopaque) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            if (self.left == 0) return true;
            self.left -= 1;
            return false;
        }
    };
    for (0..@intCast(total)) |i| {
        var state: Stop = .{ .left = i + 1 }; // constructor also polls
        var op = try Source.resolvePortSession(&result, edge, .tail, .{ .cancellation = .{ .context = &state, .is_requested = Stop.poll } });
        defer op.deinit();
        const stopped = op.run();
        try equal(i, stopped.total_work);
        try equal(error.Cancelled, stopped.outcome.?.failure);
        try equal(0, op.advance(1).work_used);
    }
    var interrupted = try Source.portMatchesSession(&result, edge, .tail, .{});
    defer interrupted.deinit();
    try expect(interrupted.run().target != null);
    interrupted.cancel();
    const p = interrupted.run();
    try expect(p.target == null and p.outcome.?.failure == error.Cancelled and p.matches_emitted == 1);
}

test "runtime session execution and reentrant cancellation" {
    const R = dot.ir.Lowering(.{ .runtime_policy = true }).From(Dot);
    var result = try R.parse(a, sample, .{});
    defer result.deinit();
    var it = try result.ir().?.edgeIterator(.{});
    defer it.deinit();
    const edge = (try it.next()).?;
    var disabled = try R.resolvePortSession(&result, edge, .head, .{});
    defer disabled.deinit();
    try expectError(error.MeteringDisabled, disabled.advance(1));
    try expect(disabled.run().outcome.?.success == .absent);
    const Cancel = struct {
        session: ?*@TypeOf(disabled) = null,
        polls: usize = 0,
        fn check(ctx: ?*anyopaque) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.polls += 1;
            if (self.session) |op| op.cancel();
            return false;
        }
    };
    var state: Cancel = .{};
    const hook: dot.Cancellation = .{ .is_requested = Cancel.check, .context = &state };
    var op = try R.resolvePortSession(&result, edge, .tail, .{ .policy = .{ .execution = .{ .metering = true, .cancellation = true, .cancellation_interval = 5 } }, .cancellation = hook });
    defer op.deinit();
    try equal(11, (try op.advance(11)).work_used);
    try equal(4, state.polls);
    state.session = &op;
    const stopped = try op.advance(0);
    try equal(error.Cancelled, stopped.outcome.?.failure);
    try equal(0, stopped.work_used);
    try equal(0, op.run().work_used);
    try equal(5, state.polls);
    try expectError(error.InvalidCancellationInterval, R.portMatchesSession(&result, edge, .tail, .{ .policy = .{ .execution = .{ .cancellation_interval = 0 } } }));
}

test "disabled retention, owned identity checks and fixed-storage borrowing" {
    const D = dot.Profile(.{ .runtime_policy = true, .processors = .{ .markup = Child } });
    var disabled = try IR.From(D).parse(a, sample, .{});
    defer disabled.deinit();
    var off = try disabled.ir().?.edgeIterator(.{});
    defer off.deinit();
    try expectError(error.MarkupRetentionDisabled, disabled.resolveTailPort((try off.next()).?, .{}));

    var first = try Source.parse(a, sample, .{});
    defer first.deinit();
    var second = try Source.parse(a, sample, .{});
    defer second.deinit();
    var stream = try second.ir().?.edgeIterator(.{});
    defer stream.deinit();
    const edge = (try stream.next()).?;
    try expectError(error.InvalidHandle, first.resolveHeadPort(edge, .{}));
    const duplicate = try a.dupe(u8, sample);
    defer a.free(duplicate);
    var copy = try Source.parse(a, duplicate, .{});
    defer copy.deinit();
    try expectError(error.SourceMismatch, copy.resolveHeadPort(edge, .{}));
    var checked = try Dot.parseAndValidate(a, sample, Dot.DiagnosticSink.discard, .{});
    defer checked.deinit(a);
    const doc = &checked.dot.document.?;
    const opts = .{ .interpretation = Dot.interpretation(doc, .{}) };
    const bounds = try IR.loweringBounds(doc.capacities(), opts);
    const layout = try IR.loweringLayout(bounds.graph, bounds.scratch);
    const retained = try a.alignedAlloc(u8, .@"16", layout.graph_bytes);
    defer a.free(retained);
    const scratch = try a.alignedAlloc(u8, .@"16", layout.scratch_bytes);
    defer a.free(scratch);
    var lowered = IR.lowerCompleteIn(doc, try layout.bind(retained, scratch), opts);
    const graph = &lowered.graph.?;
    defer graph.deinit();
    const binding = try Source.bindMarkup(graph, &checked);
    const fixed_edge = try graph.edgeView(edge.edge);
    const target = (try binding.resolveTailPort(fixed_edge, .{})).resolved;
    try equal(target.nameSpan(), (try binding.resolveTailPort(edge, .{})).resolved.nameSpan());
    checked.dot.document.?.source_info.encoding = .ascii;
    defer checked.dot.document.?.source_info.encoding = .utf8;
    try expectError(error.EncodingMismatch, binding.resolveHeadPort(edge, .{}));
}

test "stopped delayed batch does not turn an unavailable declaration into a compass" {
    const D = dot.Profile(.{ .processors = .{ .markup = Child }, .policy = .{ .markup = .passthrough, .on_error = .fail_fast, .retention = .{ .markup = true } } });
    const S = IR.From(D);
    const input = "digraph {x[label=<<FOO/>>]; a[label=" ++ label ++ "];a:n->b;}";
    var checked = try D.parseAndValidate(a, input, D.DiagnosticSink.discard, .{});
    defer checked.deinit(a);
    const doc = &checked.dot.document.?;
    var graph = try IR.lowerComplete(a, doc, .{ .interpretation = D.interpretation(doc, .{}) });
    defer graph.deinit();
    const binding = try S.bindMarkup(&graph, &checked);
    for (doc.attributes) |v| try checked.requestMarkup(a, v.value);
    try D.processPendingMarkup(a, &checked, D.DiagnosticSink.discard, .{});
    var it = try graph.edgeIterator(.{});
    defer it.deinit();
    try equal(.unavailable, (try binding.resolveTailPort((try it.next()).?, .{})).unknown.reason);
}

test "string wrappers on both hosts preserve runtime context without mixing string validity into port binding" {
    const Text = @import("string_processor").Profile(.{});
    const Labels = markup.Profile(.{ .runtime_policy = true, .ports = true, .processors = .{ .string = Text }, .policy = .{ .attributes = .{ .port = .{ .string = .{ .process = .{ .validation = .{ .equals = .{ .expected = "other", .severity = .err } } } } } } } });
    const D = dot.Profile(.{ .processors = .{ .string = Text, .markup = Labels }, .policy = .{ .retention = .{ .markup = true }, .string = .passthrough, .attributes = .{ .other = .{ .string = .none } } } });
    const input = "digraph {a:\"©\"->b;a[label=<<TABLE PORT=\"&copy;\"><TR><TD>x</TD></TR></TABLE>>]}";
    var result = try IR.From(D).parse(a, input, .{ .dot = .{ .dot = .{ .markup = .{ .markup = .{ .policy = .{ .validation = .{ .references = .{ .severity = .err, .catalog = .graphviz } } } } } } } });
    defer result.deinit();
    var it = try result.ir().?.edgeIterator(.{});
    defer it.deinit();
    try expect(!result.markup.allValid());
    try equal(1, result.markupResults().?[0].result.string.errors);
    try expect((try result.resolveTailPort((try it.next()).?, .{})) == .resolved);
}

test "partial edge uses ordered uncertainty, empty and overwritten facts" {
    for ([_]struct { input: []const u8, reason: ?[]const u8 }{
        .{ .input = "strict digraph {a:n->b; a[label=" ++ label ++ "];bad->;}", .reason = "port" },
        .{ .input = "digraph {a:n->b; a[label=" ++ label ++ "];bad->;}", .reason = "shape" },
        .{ .input = "digraph {a:n->b; a[label=" ++ label ++ "];bad->;a[shape=box];}", .reason = "label" },
        .{ .input = "digraph {bad->;a:n->b;a[label=" ++ label ++ " shape=box];}", .reason = null },
    }) |case| {
        var result = try Source.parsePartial(a, case.input, .{});
        defer result.deinit();
        var edges = try result.ir().?.edgeIterator(.{});
        defer edges.deinit();
        const answer = try result.resolveTailPort((try edges.next()).?, .{});
        if (case.reason) |reason| {
            try bytes(reason, @tagName(answer.unknown.reason));
            try expect(answer.unknown.retained != null);
        } else try expect(answer == .resolved);
    }
}

test "nonparticipating concatenation skips pending children and custom provider keeps earlier provisional hits" {
    inline for (.{ Child, Slots, Slots }, 0..) |provider, i| {
        const D = dot.Profile(.{ .processors = .{ .markup = provider }, .policy = .{ .markup = .passthrough, .retention = .{ .markup = true } } });
        const S = IR.From(D);
        const input = "digraph {a:n->b;a[label=<n>+<n>]}";
        var checked = try D.parseAndValidate(a, input, D.DiagnosticSink.discard, .{});
        defer checked.deinit(a);
        const doc = &checked.dot.document.?;
        var graph = try IR.lowerComplete(a, doc, .{ .interpretation = D.interpretation(doc, .{}) });
        defer graph.deinit();
        const binding = try S.bindMarkup(&graph, &checked);
        var it = try graph.edgeIterator(.{});
        defer it.deinit();
        const edge = (try it.next()).?;
        const raw = doc.attributes[0].value;
        // Selecting only the first operand leaves the second one unknown.
        try checked.requestMarkup(a, if (i == 2) .{ .start = raw.start, .len = 3 } else raw);
        const answer = try binding.resolveTailPort(edge, .{});
        if (provider == Child) {
            try equal(.n, answer.compass);
        } else {
            try equal(.pending, answer.unknown.reason);
            try D.processPendingMarkup(a, &checked, D.DiagnosticSink.discard, .{});
            const done = try binding.resolveTailPort(edge, .{});
            if (i == 2) {
                try equal(.not_requested, done.unknown.reason);
                try equal(raw.start, done.unknown.retained.?.envelope().start);
            } else try expect(done == .ambiguous);
        }
    }
}

test "enabling declarations preserves fragment diagnostics and coverage on valid, rejected and incomplete labels" {
    const Plain = markup.Profile(.{ .policy = .{ .retention = .{ .partial = true } } });
    for ([_][]const u8{
        "<TABLE PORT=\"x\"><TR><TD>x</TD></TR></TABLE>",
        "<TABLE><TD PORT=\"n\">x</TD></TABLE>",
        "<TABLE>ignored<TR><TD PORT=\"p\" port=\"q\">x</TD></TR></TABLE>",
        "<TABLE><TR><TD PORT=\"p\" PORT=\"q\"><FOO/>",
        "<TABLE><TR><TD PORT=\"p\" BORDER=\"wrong\">&missing;</TD></TR></TABLE>",
    }) |input| {
        var before: markup.FixedDiagnosticBag(16) = .{};
        var after: markup.FixedDiagnosticBag(16) = .{};
        const fragment = try markup.Fragment.init(input, 42);
        var plain = try Plain.parseAndValidate(a, fragment, before.sink(), .{});
        defer plain.deinit();
        var enabled = try Child.parseAndValidate(a, fragment, after.sink(), .{});
        defer enabled.deinit();
        try equal(plain.documentValid(), enabled.documentValid());
        try equal(plain.has_errors, enabled.has_errors);
        try equal(plain.parse.outcome, enabled.parse.outcome);
        try std.testing.expectEqualDeep(plain.validation, enabled.validation);
        try std.testing.expectEqualDeep(before.items(), after.items());
    }
}

test "a UTF-8 graph over an ASCII document keeps ASCII port-reader semantics" {
    const D = dot.Profile(.{ .source_encodings = &.{}, .processors = .{ .markup = Child }, .policy = .{ .retention = .{ .markup = true } } });
    const S = IR.From(D);
    const input = "digraph {a:\"é\"->b; a[label=<<TABLE PORT=\"&#233;\"><TR><TD>x</TD></TR></TABLE>>]}";
    var result = try S.parse(a, input, .{});
    defer result.deinit();
    var it = try result.ir().?.edgeIterator(.{});
    defer it.deinit();
    try equal(.unreadable_name, (try result.resolveTailPort((try it.next()).?, .{})).unknown.reason);
}
