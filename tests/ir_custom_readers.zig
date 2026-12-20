const std = @import("std");
const dot = @import("dot_parser");

const Color = struct {
    r: u8,
    g: u8,
    b: u8,

    pub const Reader = HexColorReader;
};

const HexColorReader = struct {
    pub const Value = Color;
    pub const Error = error{ MissingHash, BadHexDigit, TooManyDigits, ShortColor };

    started: bool = false,
    digits: u3 = 0,
    rgb: u24 = 0,

    pub fn feed(self: *@This(), item: dot.logical.Scalar) Error!void {
        const c = item.codepoint;
        if (!self.started) {
            if (c != '#') return error.MissingHash;
            self.started = true;
            return;
        }
        if (self.digits == 6) return error.TooManyDigits;
        const digit: u24 = switch (c) {
            '0'...'9' => c - '0',
            'a'...'f', 'A'...'F' => (c | 0x20) - 'a' + 10,
            else => return error.BadHexDigit,
        };
        self.rgb = (self.rgb << 4) | digit;
        self.digits += 1;
    }

    pub fn finish(self: *@This()) Error!?Value {
        if (self.digits != 6) return error.ShortColor;
        return .{
            .r = @truncate(self.rgb >> 16),
            .g = @truncate(self.rgb >> 8),
            .b = @truncate(self.rgb),
        };
    }
};

const t = std.testing;
const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true, .cancellation = true } } });
const Runtime = dot.ir.Lowering(.{ .runtime_policy = true });
const expected = Color{ .r = 255, .g = 87, .b = 51 };

fn first(g: anytype) @TypeOf(g.*).ValueView {
    var nodes = g.nodeIterator();
    return nodes.next().?.attribute("v").?.value();
}

test "the same reader accepts a split color without building a graph" {
    var input = try dot.identifier.LogicalReader(.utf8).init(.{
        .bytes = "\"#ff\" + \"5733\"",
        .origin = 100,
    });
    var reader: Color.Reader = .{};
    while (true) {
        switch (input.step()) {
            .pending => {},
            .scalar => |item| try reader.feed(item),
            .failure => return error.BadFixture,
            .end => break,
        }
    }
    const got = (try reader.finish()) orelse return error.UnexpectedPause;
    try std.testing.expectEqual(Color{ .r = 255, .g = 87, .b = 51 }, got);
}

test "both forms resolve to one conversion, type and session without widening built-in errors" {
    const source =
        \\digraph { node [v="#ff5733"]; a; b [v="#ff" + "5733"] }
    ;
    var r = try IR.parse(t.allocator, source, .{});
    defer r.deinit();
    const g = r.ir().?;
    const before = g.retainedBytes();
    var nodes = g.nodeIterator();
    while (nodes.next()) |node| {
        const v = node.attribute("v").?.value();
        const Conversion = dot.ir.ReadError || HexColorReader.Error;
        const Direct = Conversion || error{InvalidReader};
        const Bounded = Direct || error{ WorkLimit, Cancelled };
        try t.expect(@TypeOf(v.read(Color)) == Direct!Color);
        try t.expect(@TypeOf(v.readAsWith(HexColorReader, .{})) == Bounded!Color);
        try t.expect(@TypeOf(v.read(u32)) == dot.ir.ReadError!u32);
        try t.expect(IR.ReadSession(Color) == IR.ReadAsSession(HexColorReader));
        try t.expect(@FieldType(IR.ReadSession(Color).Problem, "reason") == Conversion);
        try t.expect(IR.ReadSession(f64).Problem == dot.ir.ReadProblem);
        try t.expectEqual(expected, try v.read(Color));
        try t.expectEqual(expected, try v.readAs(HexColorReader));
        try t.expectEqual(expected, try v.readWith(Color, .{}));
        try t.expectEqual(expected, try v.readAsWith(HexColorReader, .{}));
        var op = try IR.readAsSession(v, HexColorReader, .{});
        defer op.deinit();
        var other = try IR.readSession(v, Color, .{});
        defer other.deinit();
        try t.expectEqual(expected, op.run().outcome.?.success);
        try t.expectEqual(expected, other.run().outcome.?.success);
        try t.expectEqual(v.raw().?.len + 1, op.total_work);
        try t.expectEqual(op.total_work, other.total_work);
        try t.expectEqual(0, op.peakBytes());
        try t.expect(op.problem() == null);
    }
    try t.expectEqual(before, g.retainedBytes());
}

const Mode = enum {
    red,
    green,
    // This declaration must never change built-in enum parsing.
    pub const Reader = struct {
        pub const Value = Mode;
        pub const Error = error{NotRed};
        pub fn feed(_: *@This(), item: dot.logical.Scalar) Error!void {
            if (item.codepoint != 'R') return error.NotRed;
        }
        pub fn finish(_: *@This()) Error!?Value {
            return .red;
        }
    };
};

const Nullable = struct {
    pub const Value = ?u8;
    pub const Error = error{};
    pub fn feed(_: *@This(), _: dot.logical.Scalar) Error!void {}
    pub fn finish(_: *@This()) Error!?Value {
        return @as(Value, null);
    }
};

test "explicit selection bypasses enum matching and a null payload is a success" {
    var r = try IR.parse(t.allocator, "graph { a[v=R] b[v=red] }", .{});
    defer r.deinit();
    var nodes = r.ir().?.nodeIterator();
    const v = nodes.next().?.attribute("v").?.value();
    try t.expectError(error.InvalidValue, v.read(Mode));
    try t.expectEqual(Mode.red, try v.readAs(Mode.Reader));
    try t.expectEqual(Mode.red, try v.readAsWith(Mode.Reader, .{}));
    var s = try IR.readAsSession(v, Mode.Reader, .{});
    defer s.deinit();
    try t.expectEqual(Mode.red, s.run().outcome.?.success);
    const red = nodes.next().?.attribute("v").?.value();
    try t.expectEqual(Mode.red, try red.read(Mode));
    try t.expectError(error.NotRed, red.readAs(Mode.Reader));
    try t.expect((try v.readAs(Nullable)) == null);
    var op = try IR.readAsSession(v, Nullable, .{});
    defer op.deinit();
    try t.expect(op.advance(1).outcome == null);
    try t.expect(op.advance(1).outcome.?.success == null);
    try t.expect(op.problem() == null);
}

const PhaseResult = enum { success, contract, failure };

fn Delayed(comptime limit: u32, comptime action: PhaseResult) type {
    return struct {
        pub const Error = error{ BadInput, BadResult };
        pub const Value = u32;
        pub const max_finish_steps = limit;
        calls: u32 = 0,
        count: u32 = 0,
        failed: bool = false,
        pub fn feed(self: *@This(), item: dot.logical.Scalar) Error!void {
            if (self.failed or self.calls != 0) unreachable;
            if (item.codepoint == '!') {
                self.failed = true;
                return error.BadInput;
            }
            self.count += 1;
        }
        pub fn finish(self: *@This()) Error!?Value {
            if (self.failed or self.calls >= limit or self.count == 0) unreachable;
            self.calls += 1;
            if (self.calls < limit) return null;
            return switch (action) {
                .contract => null,
                .failure => error.BadResult,
                .success => self.count,
            };
        }
    };
}

test "credit accounting includes finalization, one-short pauses, latching and broken contracts" {
    const Three = Delayed(3, .success);
    var r = try IR.parse(t.allocator, "graph { a[v=\"#ff\" + \"5733\"] }", .{});
    defer r.deinit();
    const v = first(r.ir().?);
    try t.expectEqual(7, try v.readAs(Three));
    for (0..17) |limit| {
        const limits: dot.ir.Limits = .{ .max_work = limit, .max_bytes = 0 };
        try t.expectError(error.WorkLimit, v.readAsWith(Three, .{ .limits = limits }));
        var s = try IR.readAsSession(v, Three, .{ .limits = limits });
        defer s.deinit();
        try t.expect(s.advance(@intCast(limit)).outcome == null);
        try t.expectEqual(limit, s.total_work);
        try t.expect(s.advance(0).outcome == null);
        try t.expectEqual(error.WorkLimit, s.advance(1).outcome.?.failure);
        try t.expect(s.problem() == null);
        s.cancel();
        try t.expectEqual(0, s.run().work_used);
        try t.expectEqual(error.WorkLimit, s.outcome.?.failure);
    }
    try t.expectEqual(7, try v.readAsWith(Three, .{ .limits = .{ .max_work = 17 } }));
    var ok = try IR.readAsSession(v, Three, .{ .limits = .{ .max_work = 17 } });
    defer ok.deinit();
    try t.expect(ok.advance(14).outcome == null);
    try t.expect(ok.advance(1).outcome == null);
    try t.expect(ok.advance(1).outcome == null);
    try t.expectEqual(7, ok.advance(1).outcome.?.success);
    ok.cancel();
    try t.expectEqual(7, ok.run().outcome.?.success);
    try t.expectEqual(17, ok.total_work);
    inline for (.{ Delayed(1, .contract), Delayed(3, .contract), Delayed(3, .failure) }) |R| {
        const reason = if (R == Delayed(3, .failure)) error.BadResult else error.InvalidReader;
        try t.expectError(reason, v.readAs(R));
        try t.expectError(reason, v.readAsWith(R, .{}));
        var s = try IR.readAsSession(v, R, .{});
        defer s.deinit();
        try t.expectEqual(reason, s.run().outcome.?.failure);
        try t.expectEqual(14 + R.max_finish_steps, s.total_work);
        if (reason == error.BadResult) {
            try t.expectEqual(error.BadResult, s.problem().?.reason);
            try t.expectEqual(v.span().?, s.problem().?.location.?.span);
        } else try t.expect(s.problem() == null);
    }
}

test "reader failures stay provisional until the host has checked the entire expression" {
    const source = "graph { a; b[v=\"\"+\"\"]; c[v=\"#ff\" + \"5Z33\"]; d[v=\"#ff\"]; e[v=\"red\" + <x>]; f[v=\"red\xff\"]; g[v=\"#ff5733x\"] }";
    var result = try IR.parse(t.allocator, source, .{});
    defer result.deinit();
    var nodes = result.ir().?.nodeIterator();
    const Case = struct { reason: @FieldType(IR.ReadSession(Color).Problem, "reason"), highlight: ?[]const u8 };
    for ([_]Case{
        .{ .reason = error.ImplicitEmpty, .highlight = null },
        .{ .reason = error.EmptyValue, .highlight = "\"\"+\"\"" },
        .{ .reason = error.BadHexDigit, .highlight = "Z" },
        .{ .reason = error.ShortColor, .highlight = "\"#ff\"" },
        .{ .reason = error.UnsupportedValueForm, .highlight = "<" },
        .{ .reason = error.InvalidIdentifier, .highlight = "\xff" },
        .{ .reason = error.TooManyDigits, .highlight = "x" },
    }) |case| {
        const v = nodes.next().?.attribute("v").?.value();
        try t.expectError(case.reason, v.readAs(HexColorReader));
        try t.expectError(case.reason, v.readWith(Color, .{}));
        var op = try IR.readSession(v, Color, .{});
        defer op.deinit();
        while (op.advance(1).outcome == null) try t.expect(op.problem() == null);
        const problem = op.problem().?;
        try t.expectEqual(case.reason, problem.reason);
        if (case.highlight) |bytes| {
            const loc = problem.location.?;
            try t.expectEqualStrings(bytes, loc.span.slice(source));
            if (case.reason == error.BadHexDigit) try t.expectEqual(v.span().?.start + 8, loc.segment_start);
            if (case.reason == error.UnsupportedValueForm) {
                try t.expectEqual(loc.span.start, loc.segment_start);
                try t.expectEqual(9, op.total_work);
            }
        } else try t.expect(problem.location == null);
        try t.expectError(error.WorkLimit, v.readAsWith(HexColorReader, .{ .limits = .{ .max_work = op.total_work - 1 } }));
    }
}

test "stop polling at the exact credit across pending errors, glue and finish steps" {
    const R = Delayed(3, .success);
    const Hook = struct {
        polls: u32 = 0,
        stop: u32,
        op: ?*Runtime.ReadAsSession(R) = null,
        fn poll(ctx: ?*anyopaque) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            self.polls += 1;
            if (self.polls != self.stop) return false;
            if (self.op) |op| {
                op.cancel();
                return false;
            }
            return true;
        }
        fn token(self: *@This()) dot.ir.Cancellation {
            return .{ .context = self, .is_requested = poll };
        }
    };
    const source = "graph {a[v=\"ab\" /* x */ + \"cd\"]; b[v=\"!abc\" + \"suffix\"]}";
    var result = try IR.parse(t.allocator, source, .{});
    defer result.deinit();
    var nodes = result.ir().?.nodeIterator();
    while (nodes.next()) |node| {
        const v = node.attribute("v").?.value();
        const rejected = v.raw().?[1] == '!';
        const total: u32 = @intCast(v.raw().?.len + @as(usize, if (rejected) 1 else 3));
        var hook: Hook = .{ .stop = 1 };
        try t.expectError(error.Cancelled, IR.readAsSession(v, R, .{ .cancellation = hook.token() }));
        var disabled = try Runtime.readAsSession(v, R, .{ .cancellation = hook.token() });
        defer disabled.deinit();
        try t.expectError(error.MeteringDisabled, disabled.advance(1));
        const done = disabled.run();
        try t.expectEqual(1, hook.polls);
        try t.expectEqual(total, done.total_work);
        if (rejected) try t.expectEqual(error.BadInput, done.outcome.?.failure) else try t.expectEqual(4, done.outcome.?.success);
        for (0..total) |stop| {
            hook = .{ .stop = @intCast(stop + 1) };
            try t.expectError(error.Cancelled, v.readAsWith(R, .{ .cancellation = hook.token() }));
            try t.expectEqual(stop + 1, hook.polls);
        }
        for ([_]u32{ 1, 2, 5, 16, 128 }) |interval| {
            var stop: u32 = 0;
            while (stop < total) : (stop += interval) {
                hook = .{ .stop = 2 + stop / interval };
                var s = try Runtime.readAsSession(v, R, .{ .cancellation = hook.token(), .policy = .{ .execution = .{ .metering = true, .cancellation = true, .cancellation_interval = interval } } });
                defer s.deinit();
                if (hook.stop % 2 == 0) hook.op = &s;
                const end = try s.advance(if (stop == 0) 0 else 256);
                try t.expectEqual(stop, end.total_work);
                try t.expectEqual(error.Cancelled, end.outcome.?.failure);
                try t.expect(s.problem() == null);
                try t.expectEqual(0, s.run().work_used);
                try t.expectEqual(hook.stop, hook.polls);
            }
        }
    }
}

test "custom readers see decoded scalars, port separators and original physical positions" {
    const Native = dot.ir.Lowering(.{ .source_encodings = &.{ .ascii, .utf8, .utf16, .utf32 }, .policy = .{ .execution = .{ .metering = true } } });
    const input = "digraph { a[v=\"#ff\" + \"5Z33\"]; b[v=\"#ff\" + \"5733\"]; a:<42> -> b; a:42:n -> c; a->d[tailport=<42>] }";
    inline for (.{ .ascii, .utf8, .utf16le, .utf16be, .utf32le, .utf32be }) |actual| {
        const E = dot.encoding.Reader(actual);
        var bytes: [input.len * E.width]u8 = @splat(0);
        const index = if (actual == .utf16be or actual == .utf32be) E.width - 1 else 0;
        for (input, 0..) |byte, i| bytes[i * E.width + index] = byte;
        var r = try Native.parse(t.allocator, &bytes, .{ .dot = .{ .encoding = actual } });
        defer r.deinit();
        const g = r.ir().?;
        const v = first(g);
        var bad = try Native.readAsSession(v, HexColorReader, .{});
        defer bad.deinit();
        try t.expectEqual(error.BadHexDigit, bad.run().outcome.?.failure);
        const loc = bad.problem().?.location.?;
        try t.expectEqual(v.span().?.start + 10 * E.width, loc.span.start);
        try t.expectEqual(v.span().?.start + 8 * E.width, loc.segment_start);
        try t.expectEqual(E.width, loc.span.len);
        try t.expectEqual(15, bad.total_work);
        var nodes = g.nodeIterator();
        _ = nodes.next();
        const ok = nodes.next().?.attribute("v").?.value();
        try t.expectEqual(expected, try ok.read(Color));
        var stream = try g.edgeIterator(.{});
        defer stream.deinit();
        const Count = Delayed(1, .success);
        for ([_]u32{ 2, 4 }) |count| {
            const port = (try (try stream.next()).?.attribute("tailport")).?.value();
            try t.expectEqual(count, try port.readAs(Count));
        }
        const written = (try (try stream.next()).?.attribute("tailport")).?.value();
        try t.expectError(error.UnsupportedValueForm, written.readAs(Count));
    }
}

test "preserve escapes, Unicode scalars, long glue and grant-independent credits" {
    const R = Delayed(3, .success);
    const source =
        "graph {a[v=\"a😀\" /* " ++ @as([2048]u8, @splat('x')) ++ " */ + \"é\\N\"]}";
    var r = try IR.parse(t.allocator, source, .{});
    defer r.deinit();
    const v = first(r.ir().?);
    // Five scalars. The preserved escape emits one extra tail. The first
    // finish call shares end, then there are two more finish calls.
    const total = v.raw().?.len + 4;
    try t.expectEqual(5, try v.readAs(R));
    try t.expectEqual(5, try v.readAsWith(R, .{ .limits = .{ .max_work = total, .max_bytes = 0 } }));
    var rng = std.Random.DefaultPrng.init(0x4c2);
    for (0..32) |i| {
        var s = try IR.readAsSession(v, R, .{ .limits = .{ .max_work = total, .max_bytes = 0 } });
        defer s.deinit();
        while (true) {
            const grant: u32 = switch (i) {
                0 => 1,
                1 => 4096,
                else => rng.random().intRangeAtMost(u32, 1, 91),
            };
            const p = s.advance(grant);
            try t.expect(p.work_used > 0 and p.work_used <= grant);
            if (p.outcome) |outcome| {
                try t.expectEqual(5, outcome.success);
                try t.expectEqual(total, p.total_work);
                break;
            }
        }
    }
}

test "event and Document lowering preserve defaults, strict updates and partial uncertainty" {
    const E = IR.FromEvents(dot.Profile(.{}));
    inline for (.{ IR, E }) |Source| {
        var r = try Source.parse(t.allocator, "strict digraph { node [v=\"#ff5733\"]; a->b[v=old]; a->b[v=\"#ff\"+\"5733\"] }", .{});
        defer r.deinit();
        const graph = r.ir().?;
        try t.expectEqual(expected, try first(graph).read(Color));
        var edges = try graph.edgeIterator(.{});
        defer edges.deinit();
        const edge = (try edges.next()).?;
        try t.expectEqual(expected, try (try edge.attribute("v")).?.value().readAs(HexColorReader));
        var folded = try graph.materialize(.{});
        defer folded.deinit();
        var it = folded.edgeIterator();
        try t.expectEqual(expected, try it.next().?.attribute("v").?.value().read(Color));
        var partial = try Source.parsePartial(t.allocator, "digraph { a[v=\"#ff5733\"]; broken ->; b[v=\"#ff5733\"]; a->b }", .{});
        defer partial.deinit();
        var nodes = partial.ir().?.nodeIterator();
        const node = nodes.next().?;
        const gap = node.attribute("v").unknown;
        var op = try IR.readSession(gap.retained.?.value(), Color, .{});
        defer op.deinit();
        try t.expectEqual(expected, op.run().outcome.?.success);
        try t.expectEqualDeep(gap.uncertainty, node.attribute("v").unknown.uncertainty);
        try t.expectEqual(expected, try nodes.next().?.attribute("v").known.?.value().read(Color));
    }
}

test "fixed storage with no scratch left honors inherited work and explicit replacement" {
    const Plain = dot.ir.Lowering(.{});
    const Dot = dot.Profile(.{});
    const G = Plain.FixedGraphStorage(.{ .nodes = 1, .scopes = 1, .occurrences = 1, .mentions = 1, .declarations = 1, .attributes = 1, .attribute_keys = 1, .attribute_states = 4 });
    const S = Plain.FixedLoweringScratch(G, .{ .nesting = 2, .edge_nesting = 1, .pending_endpoints = 1 });
    var retained: G = .{};
    var scratch: S = .{};
    var parsed = Dot.parseAndValidate(t.allocator, "graph { a[v=\"#ff\" + \"5733\"] }", dot.diagnostic.discard, .{});
    defer parsed.deinit(t.allocator);
    const doc = &parsed.document.?;
    var lowered = Plain.lowerCompleteIn(doc, .{ .graph = retained.storage(), .scratch = scratch.storage() }, .{ .interpretation = Dot.interpretation(doc, .{}) });
    try t.expectEqual(.success, lowered.outcome);
    defer lowered.graph.?.deinit();
    @memset(&scratch.bytes, 0xcd);
    lowered.graph.?.limits.max_work = 0;
    const v = first(&lowered.graph.?);
    try t.expectEqual(expected, try v.readAs(HexColorReader));
    try t.expectError(error.WorkLimit, v.readWith(Color, .{}));
    var op = try Plain.readSession(v, Color, .{ .limits = .{ .max_bytes = 0, .max_work = 15 } });
    defer op.deinit();
    try t.expectEqual(expected, op.run().outcome.?.success);
    try t.expectEqual(0, op.peakBytes());
}
