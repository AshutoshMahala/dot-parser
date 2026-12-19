const std = @import("std");
const dot = @import("dot_parser");
const t = std.testing;
const a = t.allocator;
const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true, .cancellation = true } } });

fn first(graph: anytype) @TypeOf(graph.*).ValueView {
    var nodes = graph.nodeIterator();
    return nodes.next().?.attribute("v").?.value();
}

fn all(v: anytype, comptime T: type, expected: dot.ir.ReadError!T) !void {
    var op = try IR.readSession(v, T, .{});
    defer op.deinit();
    const result = op.run().outcome.?;
    if (expected) |answer| {
        try t.expectEqual(answer, try v.read(T));
        try t.expectEqual(answer, try v.readWith(T, .{}));
        try t.expectEqual(answer, result.success);
        try t.expect(op.problem() == null);
    } else |err| {
        try t.expectError(err, v.read(T));
        try t.expectError(err, v.readWith(T, .{}));
        try t.expectEqual(err, result.failure);
        try t.expectEqual(err, op.problem().?.reason);
    }
}

test "integer, boolean and enum reads share whole-value semantics" {
    var result = try IR.parse(a, "digraph { a[v=\"0\" + \"42\"]; b[v=true]; c[v=rectangle] }", .{});
    defer result.deinit();
    const graph = result.ir().?;
    var nodes = graph.nodeIterator();
    const num = first(graph);
    try all(num, u8, 42);
    try all(num, u1, error.ValueOverflow);
    try all(num, i1, error.ValueOverflow);
    try all(num, bool, error.InvalidValue);
    _ = nodes.next();
    try all(nodes.next().?.attribute("v").?.value(), bool, true);
    const v = nodes.next().?.attribute("v").?.value();
    try all(v, enum { rectangle, other }, .rectangle);
    try all(v, enum { z, y, rectangle, rect, box, ellipse, triangle, circle }, .rectangle);
}

test "integer bounds include signed minima and nonstandard bit widths" {
    inline for (.{ i1, u1, i3, u5, u32, i64, u64, i127, i128, u128 }) |T| {
        const min = std.math.minInt(T);
        const max = std.math.maxInt(T);
        const input = std.fmt.comptimePrint("graph {{a[v=\"{d}\"];b[v=\"{d}\"];c[v=\"{d}\"];d[v=\"{d}\"]}}", .{ max, min, max + 1, min - 1 });
        var result = try IR.parse(a, input, .{});
        defer result.deinit();
        var nodes = result.ir().?.nodeIterator();
        try all(nodes.next().?.attribute("v").?.value(), T, max);
        try all(nodes.next().?.attribute("v").?.value(), T, min);
        try all(nodes.next().?.attribute("v").?.value(), T, error.ValueOverflow);
        try all(nodes.next().?.attribute("v").?.value(), T, if (min == 0) error.InvalidValue else error.ValueOverflow);
    }
}

test "long numerals retain bounded state and a bad suffix still outranks overflow" {
    const zeros: [8192]u8 = @splat('0');
    const nines: [8192]u8 = @splat('9');
    var r = try IR.parse(a, "graph {a[v=\"" ++ zeros ++ "42\"]; b[v=\"" ++ nines ++ "\"]; c[v=\"9-\"]}", .{});
    defer r.deinit();
    var nodes = r.ir().?.nodeIterator();
    try all(nodes.next().?.attribute("v").?.value(), u8, 42);
    try all(nodes.next().?.attribute("v").?.value(), i128, error.ValueOverflow);
    try all(nodes.next().?.attribute("v").?.value(), i1, error.InvalidValue);
}

test "host framing outranks syntax, syntax outranks overflow, and the winning location survives pauses" {
    const Case = struct { raw: []const u8, err: dot.ir.ReadError = error.InvalidValue, highlight: []const u8, whole: bool = false };
    for ([_]Case{
        .{ .raw = "\"2\" + \"56\"", .err = error.ValueOverflow, .highlight = "6" },
        .{ .raw = "\"256x\"", .highlight = "x" },
        .{ .raw = "\"999999999999999\" /*...*/ + \"abc\"", .highlight = "a" },
        .{ .raw = "\"256\" + <2>", .err = error.UnsupportedValueForm, .highlight = "<" },
        .{ .raw = "\"bad\" + <2>", .err = error.UnsupportedValueForm, .highlight = "<" },
        .{ .raw = "\"bad\xff\"", .err = error.InvalidIdentifier, .highlight = "\xff" },
        .{ .raw = "\"\" + \"\"", .err = error.EmptyValue, .highlight = "\"\" + \"\"", .whole = true },
        .{ .raw = "<>", .err = error.UnsupportedValueForm, .highlight = "<" },
        .{ .raw = "\"4\" /*gap*/ + \"x\"", .highlight = "x" },
        .{ .raw = "\"0x2a\"", .highlight = "x" },
        .{ .raw = "\"4.0\"", .highlight = "." },
        .{ .raw = "\"42px\"", .highlight = "p" },
        .{ .raw = "\"4_2\"", .highlight = "_" },
        .{ .raw = "\" 42\"", .highlight = " " },
        .{ .raw = "\"+42\"", .highlight = "+" },
        .{ .raw = "\"-0\"", .highlight = "-" },
        .{ .raw = "\"1\\\"\"", .highlight = "\\\"" },
        .{ .raw = "\"😀\"", .highlight = "😀" },
    }) |case| {
        const source = try std.fmt.allocPrint(a, "digraph {{ a[v={s}] }}", .{case.raw});
        defer a.free(source);
        var r = try IR.parse(a, source, .{});
        defer r.deinit();
        const v = first(r.ir().?);
        try all(v, u8, case.err);
        var op = try IR.readSession(v, u8, .{});
        defer op.deinit();
        while (op.advance(1).outcome == null) try t.expect(op.problem() == null);
        const problem = op.problem().?;
        try t.expectEqual(case.err, problem.reason);
        const loc = problem.location.?;
        try t.expectEqual(case.whole, loc.mapping == .enclosing);
        try t.expectEqualStrings(case.highlight, loc.span.slice(source));
        if (case.err == error.UnsupportedValueForm) try t.expectEqual(loc.span.start, loc.segment_start);
        try t.expectEqualStrings(case.raw, v.raw().?);
        try t.expect(r.checking.outcome == .success);
    }
}

test "empty values, sign alone, strict booleans and logical DOT escapes" {
    const input =
        \\graph { a; b[v=""]; c[v="-"]; d[v="-0"]; e[v="fa" + "lse"]; f[v="TRUE"];
        \\g[v=yes]; h[v=1]; i[v="tru"]; j[v="true!"]; k[v="\N"]; l[v="&amp;"];
        \\m[v="4\
        \\2"]; n[v="000255"] }
    ;
    var result = try IR.parse(a, input, .{});
    defer result.deinit();
    var nodes = result.ir().?.nodeIterator();
    const implicit = nodes.next().?.attribute("v").?.value();
    try all(implicit, u8, error.ImplicitEmpty);
    var op = try IR.readSession(implicit, bool, .{});
    defer op.deinit();
    try t.expectEqual(error.ImplicitEmpty, op.advance(1).outcome.?.failure);
    try t.expect(op.problem().?.location == null);
    try all(nodes.next().?.attribute("v").?.value(), bool, error.EmptyValue);
    try all(nodes.next().?.attribute("v").?.value(), i8, error.InvalidValue);
    try all(nodes.next().?.attribute("v").?.value(), i8, 0);
    try all(nodes.next().?.attribute("v").?.value(), bool, false);
    for (0..5) |_| try all(nodes.next().?.attribute("v").?.value(), bool, error.InvalidValue);
    try all(nodes.next().?.attribute("v").?.value(), enum { @"\\N" }, .@"\\N");
    try all(nodes.next().?.attribute("v").?.value(), enum { @"&amp;" }, .@"&amp;");
    try all(nodes.next().?.attribute("v").?.value(), u8, 42);
    try all(nodes.next().?.attribute("v").?.value(), u8, 255);
}

test "enum exact names retain discriminants, prefixes, case and Unicode" {
    const Large = enum(i32) { rectangle = 300, @"in progress" = 0, rect = -7, a, @"café" = 8, @"😀", box, boxed };
    const Small = enum(i8) { boxed = 9, box = -12, @"😀" };
    var result = try IR.parse(a,
        \\digraph { a[v="re" + "ct"]; b[v=rectangle]; c[v="in progress"]; d[v="café"]; e[v="😀"];
        \\f[v=box]; g[v=boxed]; h[v=Box]; i[v="boxe"]; j[v="café"]; k[v=300] }
    , .{});
    defer result.deinit();
    var nodes = result.ir().?.nodeIterator();
    for ([_]?Large{ .rect, .rectangle, .@"in progress", .@"café", .@"😀", .box, .boxed, null, null, null, null }) |expected| {
        const v = nodes.next().?.attribute("v").?.value();
        try all(v, Large, expected orelse error.InvalidValue);
        try all(v, Small, if (expected) |tag| switch (tag) {
            .@"😀" => .@"😀",
            .box => .box,
            .boxed => .boxed,
            else => error.InvalidValue,
        } else error.InvalidValue);
    }
}

test "large enum prefixes survive batching, one-step pauses and a stop before end" {
    const M = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
    const Tags = enum {
        abcdefghijklmnop00001,
        abcdefghijklmnop,
        abcdefghijklmnop00002,
        abcdefghijklmnop00003,
        abcdefghijklmnop00000,
        abcdefghijklmnop00004,
        abcdefghijklmnop00006,
        abcdefghijklmnop00005,
    };
    const input = "graph { a[v=abcdefghijklmnop]; b[v=\"abcdefghijklmnop00002\"]; c[v=abcdefghijklmnop0000x] }";
    var r = try M.parse(a, input, .{});
    defer r.deinit();
    var nodes = r.ir().?.nodeIterator();
    for ([_]?Tags{ .abcdefghijklmnop, .abcdefghijklmnop00002, null }) |tag| {
        const v = nodes.next().?.attribute("v").?.value();
        try all(v, Tags, tag orelse error.InvalidValue);
        const n: u32 = @intCast(v.raw().?.len);
        try t.expectError(error.WorkLimit, v.readWith(Tags, .{ .limits = .{ .max_work = n } }));
        for ([_]u32{ 1, 16, 17, 256 }) |grant| {
            var op = try M.readSession(v, Tags, .{ .limits = .{ .max_work = n + 1 } });
            defer op.deinit();
            while (op.advance(grant).outcome == null) {}
            try t.expectEqual(n + 1, op.total_work);
            if (tag) |expected| {
                try t.expectEqual(expected, op.run().outcome.?.success);
            } else {
                try t.expectEqual(error.InvalidValue, op.run().outcome.?.failure);
                try t.expectEqualStrings("x", op.problem().?.location.?.span.slice(input));
            }
        }
        var last = try M.readSession(v, Tags, .{});
        defer last.deinit();
        try t.expect(last.advance(n).outcome == null);
        last.cancel();
        try t.expectEqual(error.Cancelled, last.advance(1).outcome.?.failure);
        try t.expectEqual(n, last.total_work);
        try t.expect(last.problem() == null);
    }
}

test "derived names use the port reader while written overrides keep their form" {
    const input =
        \\digraph { a:42 -> b; a:<42> -> c; a -> d[tailport="42"];
        \\a -> e[tailport=<42>]; a -> f[tailport="" + <42>]; a:42:n -> g;
        \\a:"4" + "x" -> h; a:"4\"" -> i; a:"\N" -> j; a:"é" -> k }
    ;
    var r = try IR.parse(a, input, .{});
    defer r.deinit();
    var edges = try r.ir().?.edgeIterator(.{});
    defer edges.deinit();
    const Tags = enum { @"\\N", @"é" };
    for (0..10) |i| {
        const edge = (try edges.next()).?;
        const v = (try edge.attribute("tailport")).?.value();
        switch (i) {
            0...2 => try all(v, u8, 42),
            3, 4 => try all(v, u8, error.UnsupportedValueForm),
            5...7 => {
                try all(v, u8, error.InvalidValue);
                var job = try IR.readSession(v, u8, .{});
                defer job.deinit();
                const done = job.run();
                const loc = job.problem().?.location.?;
                try t.expectEqualStrings(switch (i) {
                    5 => "42:n",
                    6 => "x",
                    else => "\\\"",
                }, loc.span.slice(input));
                try t.expectEqual(i == 5, loc.mapping == .enclosing);
                if (i == 5) try t.expectEqual(6, done.total_work);
            },
            8 => try all(v, Tags, .@"\\N"),
            9 => try all(v, Tags, .@"é"),
            else => unreachable,
        }
    }
}

test "a malformed UTF-8 sequence cannot straddle port operands" {
    const input = "digraph {a:\"\xc3\" + \"\xa9\" -> b}";
    var r = try IR.parse(a, input, .{});
    defer r.deinit();
    var edges = try r.ir().?.edgeIterator(.{});
    defer edges.deinit();
    const v = (try (try edges.next()).?.attribute("tailport")).?.value();
    try all(v, enum { @"é" }, error.InvalidIdentifier);
    var op = try IR.readSession(v, u8, .{});
    defer op.deinit();
    try t.expectEqual(error.InvalidIdentifier, op.run().outcome.?.failure);
    try t.expectEqualStrings("\xc3", op.problem().?.location.?.span.slice(input));
}

test "metering includes glue, preserved tails and terminal steps, with exact work limits" {
    const Case = struct { spelling: []const u8, credits: u32, expected: dot.ir.ReadError!u8 = 42 };
    const padding: [4096]u8 = @splat('x');
    for ([_]Case{
        .{ .spelling = "42", .credits = 3 },
        .{ .spelling = "\"42\"", .credits = 5 },
        .{ .spelling = "\"4\" + \"2\"", .credits = 10 },
        .{ .spelling = "\"\\N\"", .credits = 6, .expected = error.InvalidValue },
        .{ .spelling = "\"4\" /* gap */ + \"2\"", .credits = 20 },
        .{ .spelling = "\"4\" /*" ++ padding ++ "*/ + \"2\"", .credits = 4111 },
        .{ .spelling = "\"256\"+<42>", .credits = 7, .expected = error.UnsupportedValueForm },
        .{ .spelling = "\"9999x\"", .credits = 8, .expected = error.InvalidValue },
        .{ .spelling = "\"9999\"", .credits = 7, .expected = error.ValueOverflow },
    }) |case| {
        const source = try std.fmt.allocPrint(a, "graph {{ a[v={s}] }}", .{case.spelling});
        defer a.free(source);
        var r = try IR.parse(a, source, .{});
        defer r.deinit();
        const v = first(r.ir().?);
        const exact: dot.ir.Limits = .{ .max_bytes = 0, .max_pairs = 0, .max_work = case.credits };
        const short: dot.ir.Limits = .{ .max_work = case.credits - 1 };
        try t.expectError(error.WorkLimit, v.readWith(u8, .{ .limits = short }));
        const got = v.readWith(u8, .{ .limits = exact });
        if (case.expected) |ok| try t.expectEqual(ok, try got) else |err| try t.expectError(err, got);
        for ([_]u32{ 1, 3, 64, 65535 }) |grant| {
            var session = try IR.readSession(v, u8, .{ .limits = exact });
            defer session.deinit();
            try t.expectEqual(0, session.peakBytes());
            while (true) {
                const zero = session.advance(0);
                try t.expect(zero.outcome == null and zero.work_used == 0);
                try t.expect(session.problem() == null);
                const p = session.advance(grant);
                try t.expect(p.work_used > 0 and p.work_used <= grant);
                try t.expectEqual(zero.total_work + p.work_used, p.total_work);
                if (p.outcome) |outcome| {
                    try t.expectEqual(case.credits, p.total_work);
                    if (case.expected) |ok| try t.expectEqual(ok, outcome.success) else |err| try t.expectEqual(err, outcome.failure);
                    session.cancel();
                    const again = session.run();
                    try t.expectEqualDeep(outcome, again.outcome.?);
                    try t.expectEqual(0, again.work_used);
                    break;
                }
            }
        }
        var s = try IR.readSession(v, u8, .{ .limits = short });
        defer s.deinit();
        try t.expect(s.advance(case.credits - 1).outcome == null);
        try t.expectEqual(error.WorkLimit, s.advance(1).outcome.?.failure);
        try t.expect(s.problem() == null);
    }
}

test "ASCII batches stop at grants, polling boundaries and logical framing" {
    const M = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
    const C = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .cancellation = true, .metering = true, .cancellation_interval = 17 } } });
    const Hook = struct {
        polls: u32 = 0,
        fn poll(ctx: ?*anyopaque) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.polls += 1;
            return self.polls == 3;
        }
    };
    const prefix = "00000000000000000000000000000000";
    const cases = [_]struct { raw: []const u8, err: dot.ir.ReadError, highlight: []const u8 }{
        .{ .raw = "\"" ++ prefix ++ "2560000000000000000000\"", .err = error.ValueOverflow, .highlight = "6" },
        .{ .raw = "\"" ++ prefix ++ "256000000000000000x0000000000000000\"", .err = error.InvalidValue, .highlight = "x" },
        .{ .raw = "\"" ++ prefix ++ "4\\\"000000000000000000\"", .err = error.InvalidValue, .highlight = "\\\"" },
        .{ .raw = "\"" ++ prefix ++ "256\" + <2>", .err = error.UnsupportedValueForm, .highlight = "<" },
        .{ .raw = "\"" ++ prefix ++ "x0000000000000000000\xff\"", .err = error.InvalidIdentifier, .highlight = "\xff" },
    };
    for (cases) |case| {
        const source = try std.fmt.allocPrint(a, "graph {{ a[v={s}] }}", .{case.raw});
        defer a.free(source);
        var r = try M.parse(a, source, .{});
        defer r.deinit();
        const v = first(r.ir().?);
        try all(v, u8, case.err);
        var scalar = try M.readSession(v, u8, .{});
        defer scalar.deinit();
        while (scalar.advance(1).outcome == null) {}
        const total = scalar.total_work;
        try t.expectEqualStrings(case.highlight, scalar.problem().?.location.?.span.slice(source));
        for ([_]u32{ 15, 16, 17, 32, 4096 }) |grant| {
            var op = try M.readSession(v, u8, .{});
            defer op.deinit();
            while (true) {
                const p = op.advance(grant);
                try t.expect(p.work_used <= grant);
                if (p.outcome != null) break;
            }
            try t.expectEqual(total, op.total_work);
            try t.expectEqualDeep(scalar.problem(), op.problem());
        }
        var limited = try M.readSession(v, u8, .{ .limits = .{ .max_work = total - 1 } });
        defer limited.deinit();
        try t.expectEqual(error.WorkLimit, limited.run().outcome.?.failure);
        try t.expectEqual(total - 1, limited.total_work);
        var hook: Hook = .{};
        var stopped = try C.readSession(v, u8, .{ .cancellation = .{ .context = &hook, .is_requested = Hook.poll } });
        defer stopped.deinit();
        try t.expectEqual(error.Cancelled, stopped.advance(1000).outcome.?.failure);
        try t.expectEqual(17, stopped.total_work);
        try t.expect(stopped.problem() == null);
    }
}

test "cancellation, reentrant stop and runtime overrides preserve the session contract" {
    const R = dot.ir.Lowering(.{ .runtime_policy = true });
    const Hook = struct {
        count: usize = 0,
        stop: usize = 1,
        session: ?*R.ReadSession(u8) = null,
        fn poll(ctx: ?*anyopaque) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.count += 1;
            if (self.count != self.stop) return false;
            if (self.session) |op| {
                op.cancel();
                return false;
            }
            return true;
        }
        fn token(self: *@This()) dot.ir.Cancellation {
            return .{ .context = self, .is_requested = poll };
        }
    };
    var r = try IR.parse(a, "graph {a[v=\"25699999999999\"]}", .{});
    defer r.deinit();
    const v = first(r.ir().?);
    var hook: Hook = .{};
    try t.expectError(error.Cancelled, IR.readSession(v, u8, .{ .cancellation = hook.token() }));
    hook = .{ .stop = 8 };
    try t.expectError(error.Cancelled, v.readWith(u8, .{ .cancellation = hook.token() }));
    try t.expectEqual(8, hook.count);
    var off = try R.readSession(v, u8, .{ .cancellation = hook.token() });
    defer off.deinit();
    try t.expectError(error.MeteringDisabled, off.advance(1));
    try t.expectEqual(error.ValueOverflow, off.run().outcome.?.failure);
    try t.expectEqual(8, hook.count);
    try t.expectError(error.InvalidCancellationInterval, R.readSession(v, u8, .{ .policy = .{ .execution = .{ .cancellation_interval = 0 } } }));
    const options: R.ReadSession(u8).Options = .{ .cancellation = hook.token(), .policy = .{ .execution = .{ .metering = true, .cancellation = true, .cancellation_interval = 4 } } };
    hook = .{ .stop = 4 };
    var op = try R.readSession(v, u8, options);
    defer op.deinit();
    hook.session = &op;
    const progress = try op.advance(20);
    try t.expectEqual(8, progress.work_used);
    try t.expectEqual(error.Cancelled, progress.outcome.?.failure);
    try t.expect(op.problem() == null);
    try t.expectEqual(0, op.run().work_used);
    try t.expectEqual(4, hook.count);
    hook = .{ .stop = 2 };
    var zero = try IR.readSession(v, u8, .{ .cancellation = hook.token() });
    defer zero.deinit();
    try t.expectEqual(error.Cancelled, zero.advance(0).outcome.?.failure);
    hook = .{ .stop = 3 };
    var stopped = try R.readSession(v, u8, .{ .policy = options.policy, .cancellation = hook.token(), .limits = .{ .max_work = 2 } });
    defer stopped.deinit();
    try t.expectEqual(error.Cancelled, stopped.run().outcome.?.failure);
    try t.expectEqual(2, stopped.total_work);
}

test "complete and partial results, events, strict folding and declared defaults share value reads" {
    const E = IR.FromEvents(dot.Profile(.{}));
    const source = "strict digraph { v=7; node [v=5]; a->b[v=3]; a->b[v=\"4\"+\"2\"] }";
    inline for (.{ IR, E }) |Source| {
        var result = try Source.parse(a, source, .{});
        defer result.deinit();
        const g = result.ir().?;
        const before = g.retainedBytes();
        try all(first(g), u8, 5);
        try all((try g.scopeView(.root)).attribute("v").?.value(), u8, 7);
        var stream = try g.edgeIterator(.{});
        defer stream.deinit();
        const compact = (try stream.next()).?;
        try all((try compact.attribute("v")).?.value(), u8, 42);
        var materialized = try g.materialize(.{});
        defer materialized.deinit();
        var edges = materialized.edgeIterator();
        try all(edges.next().?.attribute("v").?.value(), u8, 42);
        try t.expectEqual(before, g.retainedBytes());
        var partial = try Source.parsePartial(a, "digraph {a[v=5]; broken->; b[v=42]; a->b}", .{});
        defer partial.deinit();
        const pg = partial.ir().?;
        var nodes = pg.nodeIterator();
        const na = nodes.next().?;
        const gap = na.attribute("v").unknown;
        try all(gap.retained.?.value(), u8, 5);
        try t.expectEqualDeep(gap.uncertainty, na.attribute("v").unknown.uncertainty);
        try all(nodes.next().?.attribute("v").known.?.value(), u8, 42);
    }
}

test "fixed storage and default-off metering require no read scratch" {
    const Plain = dot.ir.Lowering(.{});
    const Dot = dot.Profile(.{});
    const G = IR.FixedGraphStorage(.{ .nodes = 1, .scopes = 1, .occurrences = 1, .mentions = 1, .declarations = 1, .attributes = 1, .attribute_keys = 1, .attribute_states = 4 });
    const S = IR.FixedLoweringScratch(G, .{ .nesting = 2, .edge_nesting = 1, .pending_endpoints = 1 });
    var retained: G = .{};
    var scratch: S = .{};
    var parsed = Dot.parseAndValidate(a, "graph { a[v=\"4\" + \"2\"] }", dot.diagnostic.discard, .{});
    defer parsed.deinit(a);
    const doc = &parsed.document.?;
    var lowered = Plain.lowerCompleteIn(doc, .{ .graph = retained.storage(), .scratch = scratch.storage() }, .{ .interpretation = Dot.interpretation(doc, .{}) });
    try t.expectEqual(.success, lowered.outcome);
    defer lowered.graph.?.deinit();
    @memset(&scratch.bytes, 0xcd);
    lowered.graph.?.limits.max_work = 0;
    const v = first(&lowered.graph.?);
    try t.expectEqual(42, try v.read(u8));
    try t.expectError(error.WorkLimit, v.readWith(u8, .{}));
    var denied = try Plain.readSession(v, u8, .{});
    defer denied.deinit();
    try t.expectEqual(error.WorkLimit, denied.run().outcome.?.failure);
    var op = try Plain.readSession(v, u8, .{ .limits = .{ .max_bytes = 0, .max_work = 10 } });
    defer op.deinit();
    try t.expectEqual(42, op.run().outcome.?.success);
}

test "native source coordinates, code units and non-ASCII enum names across grant sizes" {
    const Native = dot.ir.Lowering(.{ .source_encodings = &.{ .utf8, .utf16, .utf32 }, .policy = .{ .execution = .{ .metering = true } } });
    const Tag = enum { @"a😀", @"é", @"β", x, y, z, @"a😀b", @"aß" };
    inline for (.{ .utf8, .utf16le, .utf16be, .utf32le, .utf32be }) |actual| {
        const E = dot.encoding.Reader(actual);
        var buffer: [1024]u8 = undefined;
        var w = std.Io.Writer.fixed(&buffer);
        const input =
            \\digraph { a[v="a"+"😀"]; a:"a😀"->b; a:0:"é"->c; b[v="2" + "56"]; c[v="β"] }
        ;
        var characters = (try std.unicode.Utf8View.init(input)).iterator();
        while (characters.nextCodepoint()) |cp| {
            switch (E.width) {
                1 => try w.print("{u}", .{cp}),
                2 => if (cp <= 0xffff) try w.writeInt(u16, @intCast(cp), E.endian) else {
                    try w.writeInt(u16, @intCast(0xd800 + ((cp - 0x10000) >> 10)), E.endian);
                    try w.writeInt(u16, @intCast(0xdc00 + ((cp - 0x10000) & 0x3ff)), E.endian);
                },
                4 => try w.writeInt(u32, cp, E.endian),
                else => unreachable,
            }
        }
        var r = try Native.parse(a, w.buffered(), .{ .dot = .{ .encoding = actual } });
        defer r.deinit();
        const g = r.ir().?;
        var nodes = g.nodeIterator();
        const v = nodes.next().?.attribute("v").?.value();
        try t.expectEqual(Tag.@"a😀", try v.read(Tag));
        const units = v.raw().?.len / E.width;
        var read = try Native.readSession(v, Tag, .{ .limits = .{ .max_work = units + 1 } });
        defer read.deinit();
        while (read.advance(1).outcome == null) {}
        try t.expectEqual(Tag.@"a😀", read.run().outcome.?.success);
        try t.expectEqual(units + 1, read.total_work);
        var bad = try Native.readSession(v, enum { a }, .{});
        defer bad.deinit();
        try t.expectEqual(error.InvalidValue, bad.run().outcome.?.failure);
        const where = bad.problem().?.location.?;
        try t.expectEqual(v.span().?.start + 4 * E.width, where.segment_start);
        try t.expectEqual(where.segment_start + E.width, where.span.start);
        try t.expectEqual(4, where.span.len);
        var edges = try g.edgeIterator(.{});
        defer edges.deinit();
        const port = (try (try edges.next()).?.attribute("tailport")).?.value();
        try t.expectEqual(Tag.@"a😀", try port.readWith(Tag, .{}));
        var mismatch = try Native.readSession(port, enum { a }, .{});
        defer mismatch.deinit();
        try t.expectEqual(error.InvalidValue, mismatch.run().outcome.?.failure);
        try t.expectEqual(port.span().?.start + 2 * E.width, mismatch.problem().?.location.?.span.start);
        try t.expectEqual(4, mismatch.problem().?.location.?.span.len);
        const second = (try (try edges.next()).?.attribute("tailport")).?.value();
        try t.expectEqual(.@"0:é", try second.read(enum { @"0:é" }));
        const num = nodes.next().?.attribute("v").?.value();
        var overflow = try Native.readSession(num, u8, .{});
        defer overflow.deinit();
        try t.expectEqual(error.ValueOverflow, overflow.run().outcome.?.failure);
        try t.expectEqual(num.span().?.start + 8 * E.width, overflow.problem().?.location.?.span.start);
        try t.expectEqual(E.width, overflow.problem().?.location.?.span.len);
        try t.expectEqual(Tag.@"β", try nodes.next().?.attribute("v").?.value().read(Tag));
    }
}

test "ASCII admission remains strict even on a UTF-8 graph" {
    const D = dot.Profile(.{ .source_encodings = &.{} });
    const input = "digraph { a[v=\"é\"]; a:\"é\"->b; b[v=42] }";
    var parsed = try D.parseAndValidate(a, input, dot.diagnostic.discard, .{});
    defer parsed.deinit(a);
    const doc = &parsed.document.?;
    inline for (.{ IR, dot.ir.Lowering(.{ .source_encodings = &.{} }) }) |Profile| {
        var graph = try Profile.lowerComplete(a, doc, .{ .interpretation = D.interpretation(doc, .{}) });
        defer graph.deinit();
        const v = first(&graph);
        try t.expectEqual(.ascii, v.encoding());
        try t.expectError(error.InvalidIdentifier, v.read(enum { @"é" }));
        var stream = try graph.edgeIterator(.{});
        defer stream.deinit();
        const port = (try (try stream.next()).?.attribute("tailport")).?.value();
        var op = try Profile.readSession(port, enum { @"é" }, .{});
        defer op.deinit();
        try t.expectEqual(error.InvalidIdentifier, op.run().outcome.?.failure);
        try t.expectEqual(1, op.problem().?.location.?.span.len);
        var nodes = graph.nodeIterator();
        _ = nodes.next();
        try t.expectEqual(42, try nodes.next().?.attribute("v").?.value().read(u8));
    }
}
