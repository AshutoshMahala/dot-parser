//! Typed floating-point reads across direct, bounded and resumable IR paths.
const std = @import("std");
const t = std.testing;
const a = t.allocator;
const dot = @import("dot_parser");
const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
const R = dot.ir.Lowering(.{ .runtime_policy = true });
const Native = dot.ir.Lowering(.{ .source_encodings = &.{ .ascii, .utf8, .utf16, .utf32 }, .policy = .{ .execution = .{ .metering = true } } });
const midpoint32 = "1.000000059604644775390625";
const midpoint64 = "1.00000000000000011102230246251565404236316680908203125";

fn first(g: anytype) @TypeOf(g.*).ValueView {
    var nodes = g.nodeIterator();
    return nodes.next().?.attribute("v").?.value();
}

fn bits(comptime T: type, x: T) u64 {
    return @as(@Int(.unsigned, @bitSizeOf(T)), @bitCast(x));
}

fn verify(comptime Profile: type, v: anytype, comptime T: type, expected: dot.ir.ReadError!T) !u64 {
    const got = v.read(T);
    var ref = try Profile.readSession(v, T, .{});
    defer ref.deinit();
    const result = ref.run();
    const exact: dot.ir.Limits = .{ .max_work = result.total_work, .max_bytes = 0, .max_pairs = 0 };
    const short: dot.ir.Limits = .{ .max_work = result.total_work - 1 };
    const bounded = v.readWith(T, .{ .limits = exact });
    if (expected) |x| {
        try t.expectEqual(bits(T, x), bits(T, try got));
        try t.expectEqual(bits(T, x), bits(T, try bounded));
        try t.expectEqual(bits(T, x), bits(T, result.outcome.?.success));
        try t.expect(ref.problem() == null);
    } else |err| {
        try t.expectError(err, got);
        try t.expectError(err, bounded);
        try t.expectEqual(err, result.outcome.?.failure);
        try t.expectEqual(err, ref.problem().?.reason);
    }
    try t.expectError(error.WorkLimit, v.readWith(T, .{ .limits = short }));
    var denied = try Profile.readSession(v, T, .{ .limits = short });
    defer denied.deinit();
    try t.expectEqual(error.WorkLimit, denied.run().outcome.?.failure);
    try t.expect(denied.problem() == null);
    try t.expectEqual(short.max_work, denied.total_work);
    for ([_]u32{ 1, 7, 16, 17, 128, 4096 }) |grant| {
        var op = try Profile.readSession(v, T, .{ .limits = exact });
        defer op.deinit();
        try t.expectEqual(0, op.peakBytes());
        try t.expect(op.advance(0).outcome == null);
        while (true) {
            const before = op.total_work;
            const p = op.advance(grant);
            try t.expect(p.work_used <= grant and p.work_used > 0);
            try t.expectEqual(before + p.work_used, p.total_work);
            if (p.outcome != null) break;
            try t.expect(op.problem() == null);
        }
        try t.expectEqualDeep(result.outcome, op.outcome);
        try t.expectEqual(result.total_work, op.total_work);
        try t.expectEqualDeep(ref.problem(), op.problem());
        op.cancel();
        try t.expectEqual(0, op.advance(1).work_used);
        try t.expectEqualDeep(result.outcome, op.outcome);
    }
    return result.total_work;
}

test "decimal grammar, signed zero, exponents, subnormals and range errors" {
    const Case = struct {
        text: []const u8,
        narrow: dot.ir.ReadError!f32,
        wide: dot.ir.ReadError!f64,
    };
    for ([_]Case{
        .{ .text = "1", .narrow = 1, .wide = 1 },
        .{ .text = "-0", .narrow = -0.0, .wide = -0.0 },
        .{ .text = "-0e999999999999999", .narrow = -0.0, .wide = -0.0 },
        .{ .text = "0e-99999999999999999999", .narrow = 0, .wide = 0 },
        .{ .text = ".5", .narrow = 0.5, .wide = 0.5 },
        .{ .text = "-.25", .narrow = -0.25, .wide = -0.25 },
        .{ .text = "5.", .narrow = 5, .wide = 5 },
        .{ .text = "-1.e+1", .narrow = -10, .wide = -10 },
        .{ .text = "01.34e-02", .narrow = 0.0134, .wide = 0.0134 },
        .{ .text = "1e3", .narrow = 1000, .wide = 1000 },
        .{ .text = "1E+4", .narrow = 10000, .wide = 10000 },
        .{ .text = "-1.25e-3", .narrow = -0.00125, .wide = -0.00125 },
        .{ .text = "1e-45", .narrow = std.math.floatTrueMin(f32), .wide = 1e-45 },
        .{ .text = "1e-46", .narrow = error.ValueUnderflow, .wide = 1e-46 },
        .{ .text = "1e39", .narrow = error.ValueOverflow, .wide = 1e39 },
        .{ .text = "1e-320", .narrow = error.ValueUnderflow, .wide = 1e-320 },
        .{ .text = "-1e-400", .narrow = error.ValueUnderflow, .wide = error.ValueUnderflow },
        .{ .text = "1e400", .narrow = error.ValueOverflow, .wide = error.ValueOverflow },
        .{ .text = "1e9999999999999999999", .narrow = error.ValueOverflow, .wide = error.ValueOverflow },
        .{ .text = "1e-9999999999999999999", .narrow = error.ValueUnderflow, .wide = error.ValueUnderflow },
        .{ .text = "16777217", .narrow = 16777216, .wide = 16777217 },
        .{ .text = "3.4028235e38", .narrow = std.math.floatMax(f32), .wide = 3.4028235e38 },
        .{ .text = "1.7976931348623157e308", .narrow = error.ValueOverflow, .wide = std.math.floatMax(f64) },
        .{ .text = "4.9406564584124654e-324", .narrow = error.ValueUnderflow, .wide = std.math.floatTrueMin(f64) },
        .{ .text = midpoint32, .narrow = 1, .wide = 0x1.000001p0 },
        // The extra digit is lost if the f32 conversion passes through f64.
        .{ .text = midpoint32 ++ "1", .narrow = 1 + std.math.floatEps(f32), .wide = 0x1.000001p0 },
        .{ .text = midpoint64, .narrow = 1, .wide = 1 },
    }) |case| {
        const src = try std.fmt.allocPrint(a, "graph {{a[v=\"{s}\"]}}", .{case.text});
        defer a.free(src);
        var r = try IR.parse(a, src, .{});
        defer r.deinit();
        const v = first(r.ir().?);
        _ = try verify(IR, v, f32, case.narrow);
        _ = try verify(IR, v, f64, case.wide);
    }
}

test "reject non-decimal spellings and incomplete expressions before range errors" {
    for ([_][]const u8{
        "+1",             "--1",                                         "-",   "1e",  "1.2.3",   "1E+", "1E+-1",    ".",    "-.", "e3", ".e4",
        "42px",           "42 ",                                         " 42", "1_2", "0x1.8p2", "NaN", "Infinity", "-inf",
        "０.２",
        "1e99999999999x", "1234567891234567890000000000000000000000.5x",
    }) |s| {
        const src = try std.fmt.allocPrint(a, "graph {{a[v=\"{s}\"]}}", .{s});
        defer a.free(src);
        var r = try IR.parse(a, src, .{});
        defer r.deinit();
        const v = first(r.ir().?);
        inline for (.{ f32, f64 }) |T| _ = try verify(IR, v, T, error.InvalidValue);
    }
}

test "spelling, bare short path, partial reads, defaults, ports, markup and encoding failure" {
    const src = "digraph { a; b[v=-.25]; c[v=5.]; d[v=\"12\" /* z */ + \".0e\" + \"+2\"]; e[v=\"bad\"+<2>]; f[v=\"x\xff\"];g[v=\"1.2e\"+\"-x\"]; h[v=\"1.5\"]; a:<8.5>->b; a->c[tailport=<8.5>] }";
    var r = try IR.parse(a, src, .{});
    defer r.deinit();
    const g = r.ir().?;
    var nodes = g.nodeIterator();
    for ([_]dot.ir.ReadError!f64{ error.ImplicitEmpty, -0.25, 5, 1200, error.UnsupportedValueForm, error.InvalidIdentifier, error.InvalidValue, 1.5 }, 0..) |x, i| {
        const v = nodes.next().?.attribute("v").?.value();
        _ = try verify(IR, v, f64, x);
        if (i == 6) {
            var op = try IR.readSession(v, f64, .{});
            defer op.deinit();
            _ = op.run();
            try t.expectEqualStrings("x", op.problem().?.location.?.span.slice(src));
        }
    }
    var edges = try g.edgeIterator(.{});
    defer edges.deinit();
    _ = try verify(IR, (try (try edges.next()).?.attribute("tailport")).?.value(), f32, 8.5);
    _ = try verify(IR, (try (try edges.next()).?.attribute("tailport")).?.value(), f64, error.UnsupportedValueForm);
    var p = try IR.parsePartial(a, "graph {node[v=1.5]; a; z--;} ", .{});
    defer p.deinit();
    var pn = p.ir().?.nodeIterator();
    const attr = pn.next().?.attribute("v");
    const kept = switch (attr) {
        .known => |k| k,
        .unknown => |u| u.retained,
    };
    _ = try verify(IR, kept.?.value(), f32, 1.5);
}

test "short bare halfway values still charge for exact rounding" {
    var r = try IR.parse(a, "graph {a[v=1677721.5625];b[v=1677721.6875]}", .{});
    defer r.deinit();
    var nodes = r.ir().?.nodeIterator();
    for ([_]f32{ 1677721.5, 1677721.75 }) |expected| {
        const value = nodes.next().?.attribute("v").?.value();
        _ = try verify(IR, value, f32, expected);
    }
}

test "logical code units, range failures, both byte orders" {
    inline for (.{ .ascii, .utf8, .utf16le, .utf16be, .utf32le, .utf32be }) |actual| {
        const E = dot.encoding.Reader(actual);
        const input = "graph {a[v=\"-1.\" /*x*/ + \"25e-1\"]; b[v=\"1\"+\"e-444\"]; c[v=\"12\"+\".x\"]; d[v=\"" ++ midpoint64 ++ "\"]}";
        var buf: [input.len * E.width]u8 = undefined;
        var writer = std.Io.Writer.fixed(&buf);
        for (input) |c| try writer.writeInt(@Int(.unsigned, 8 * E.width), c, E.endian);
        var r = try Native.parse(a, &buf, .{ .dot = .{ .encoding = actual } });
        defer r.deinit();
        var nodes = r.ir().?.nodeIterator();
        const v = nodes.next().?.attribute("v").?.value();
        const work = try verify(Native, v, f32, -0.125);
        try t.expectEqual(v.raw().?.len / E.width + 1, work);
        const under = nodes.next().?.attribute("v").?.value();
        _ = try verify(Native, under, f64, error.ValueUnderflow);
        var op = try Native.readSession(under, f64, .{});
        defer op.deinit();
        _ = op.run();
        try t.expect(op.problem().?.location.?.mapping == .enclosing);
        const bad = nodes.next().?.attribute("v").?.value();
        _ = try verify(Native, bad, f32, error.InvalidValue);
        var b = try Native.readSession(bad, f32, .{});
        defer b.deinit();
        _ = b.run();
        try t.expectEqual(bad.span().?.start + 7 * E.width, b.problem().?.location.?.span.start);
        try t.expectEqual(E.width, b.problem().?.location.?.span.len);
        _ = try verify(Native, nodes.next().?.attribute("v").?.value(), f64, 1.0);
    }
}

test "one million significant digits, compensating exponents and a nonzero discarded tail" {
    inline for (.{ f32, f64 }) |T| {
        const m = if (T == f32) midpoint32 else midpoint64;
        var text: std.Io.Writer.Allocating = .init(a);
        defer text.deinit();
        try text.writer.writeAll("graph {a[v=\"" ++ m ++ "\" + \"");
        try text.writer.splatByteAll('0', 1_000_000);
        try text.writer.writeAll("1\"]; b[v=\"1");
        try text.writer.splatByteAll('0', 1_000_000);
        try text.writer.writeAll("e-1000000\"]}");
        var r = try IR.parse(a, text.written(), .{});
        defer r.deinit();
        var nodes = r.ir().?.nodeIterator();
        _ = try verify(IR, nodes.next().?.attribute("v").?.value(), T, @as(T, 1.0) + std.math.floatEps(T));
        _ = try verify(IR, nodes.next().?.attribute("v").?.value(), T, 1.0);
    }
}

test "interrupt every step including the final rounding steps, latched and reentrant cancellation" {
    inline for (.{ f32, f64 }) |T| {
        const mid = try midpoint(T, a, (@as(u64, 1) << std.math.floatFractionalBits(T)) - 1);
        defer a.free(mid.digits);
        const src = try std.fmt.allocPrint(a, "graph {{a[v=\"{s}e{d}\"]}}", .{ mid.digits, mid.power });
        defer a.free(src);
        var r = try IR.parse(a, src, .{});
        defer r.deinit();
        const v = first(r.ir().?);
        const total = try verify(IR, v, T, std.math.floatMin(T));
        try t.expect(total > v.raw().?.len + 2);
        const Hook = struct {
            polls: u64 = 0,
            stop: u64,
            op: ?*R.ReadSession(T) = null,
            fn poll(ptr: ?*anyopaque) bool {
                const h: *@This() = @ptrCast(@alignCast(ptr.?));
                h.polls += 1;
                if (h.polls != h.stop) return false;
                if (h.op) |s| {
                    s.cancel();
                    return false;
                }
                return true;
            }
            fn token(h: *@This()) dot.ir.Cancellation {
                return .{ .context = h, .is_requested = poll };
            }
        };
        var h: Hook = .{ .stop = 1 };
        const options: R.ReadSession(T).Options = .{ .cancellation = h.token(), .policy = .{ .execution = .{ .cancellation = true, .metering = true } } };
        try t.expectError(error.Cancelled, R.readSession(v, T, options));
        h = .{ .stop = 2 };
        var z = try R.readSession(v, T, options);
        defer z.deinit();
        try t.expectEqual(error.Cancelled, (try z.advance(0)).outcome.?.failure);
        var plain = try R.readSession(v, T, .{});
        defer plain.deinit();
        try t.expectError(error.MeteringDisabled, plain.advance(1));
        try t.expectEqual(total, plain.run().total_work);
        for ([_]u32{ 1, 17, 64 }) |interval| {
            var opts = options;
            opts.policy.execution.cancellation_interval = interval;
            var stop: u64 = 0;
            while (stop < total) : (stop += interval) {
                h = .{ .stop = 2 + stop / interval };
                var op = try R.readSession(v, T, opts);
                defer op.deinit();
                if (stop % 2 == 0) h.op = &op;
                const progress = try op.advance(100000);
                try t.expectEqual(error.Cancelled, progress.outcome.?.failure);
                try t.expectEqual(stop, progress.total_work);
                try t.expect(op.problem() == null);
                try t.expectEqual(0, op.run().work_used);
                if (interval == 1) {
                    h = .{ .stop = stop + 1 };
                    try t.expectError(error.Cancelled, v.readWith(T, .{ .cancellation = h.token() }));
                }
            }
        }
    }
}

test "decimal runs keep exact work and error spans across quotes, comments, escapes and markup" {
    const pad = (@as([96]u8, @splat('1')));
    const cases = [_]struct { raw: []const u8, expected: dot.ir.ReadError!f64, offending: ?[]const u8 = null }{
        .{ .raw = "\"\"+\"\"", .expected = error.EmptyValue },
        .{ .raw = "\"\" + \"-\" + \".\"+\"25\"+\"e\"+\"-1\"", .expected = -0.025 },
        .{ .raw = "\"-0.\" /* \" < + */ + \"0e\" + \"04\"", .expected = -0.0 },
        .{ .raw = "\"1.\" /*\xff*/ + \"25\"", .expected = 1.25 },
        .{ .raw = "\"1\" // \" + <\n+\".5\"", .expected = 1.5 },
        .{ .raw = "\"1\"+ #skip\n\".25\"", .expected = 1.25 },
        .{ .raw = "\"1.\\\r\n25\"+\"e-3\"", .expected = 0.00125 },
        .{ .raw = "\"1.\"+\"\\N\"", .expected = error.InvalidValue, .offending = "\\" },
        .{ .raw = "\"1\"+\"\\\"\"", .expected = error.InvalidValue, .offending = "\\\"" },
        .{ .raw = "\"1\" + \"µ\"", .expected = error.InvalidValue, .offending = "µ" },
        .{ .raw = "\"1.2\" + \"3.4\"", .expected = error.InvalidValue, .offending = "." },
        .{ .raw = "\"1\" /* a */ + <2>", .expected = error.UnsupportedValueForm, .offending = "<" },
        .{ .raw = "\"x\" + <2>", .expected = error.UnsupportedValueForm, .offending = "<" },
        .{ .raw = "\"1_0\" + \"\xff\"", .expected = error.InvalidIdentifier, .offending = "\xff" },
        .{ .raw = "\"1.\" + \"" ++ pad ++ "x\"", .expected = error.InvalidValue, .offending = "x" },
        .{ .raw = "\"1e400\" + \"x\"", .expected = error.InvalidValue, .offending = "x" },
        .{ .raw = "\"1e-400\" + \"\xff\"", .expected = error.InvalidIdentifier, .offending = "\xff" },
    };
    for (cases) |case| {
        const source = try std.fmt.allocPrint(a, "graph {{a[v={s}]}}", .{case.raw});
        defer a.free(source);
        var r = try IR.parse(a, source, .{});
        defer r.deinit();
        const v = first(r.ir() orelse return error.BadFixture);
        const total = try verify(IR, v, f64, case.expected);
        var ref = try IR.readSession(v, f64, .{});
        defer ref.deinit();
        while (ref.advance(1).outcome == null) {}
        if (case.offending) |s| try t.expectEqualStrings(s, ref.problem().?.location.?.span.slice(source));
        for (0..@intCast(total)) |cut| {
            var op = try IR.readSession(v, f64, .{});
            defer op.deinit();
            const before = op.advance(@intCast(cut));
            try t.expect(before.outcome == null);
            try t.expectEqual(cut, before.work_used);
            const end = op.run();
            try t.expectEqual(total, end.total_work);
            try t.expectEqualDeep(ref.outcome, end.outcome);
            try t.expectEqualDeep(ref.problem(), op.problem());
            try t.expectError(error.WorkLimit, v.readWith(f64, .{ .limits = .{ .max_work = cut } }));
        }
    }
}

test "long decimal content and glue stop at every cancellation boundary" {
    const raw = "\"1." ++ @as([929]u8, @splat('0')) ++ "\" /* " ++ @as([68]u8, @splat('*')) ++ "x*/ + \"5\"";
    var r = try IR.parse(a, "graph { a[v=" ++ raw ++ "] }", .{});
    defer r.deinit();
    const v = first(r.ir().?);
    const credits = try verify(IR, v, f64, 1.0);
    try t.expectEqual(raw.len + 1, credits);
    const Hook = struct {
        polls: u32 = 0,
        stop: u32,
        session: ?*R.ReadSession(f64) = null,
        fn poll(p: ?*anyopaque) bool {
            const h: *@This() = @ptrCast(@alignCast(p.?));
            h.polls += 1;
            if (h.polls != h.stop) return false;
            if (h.session) |op| {
                op.cancel();
                return false;
            }
            return true;
        }
    };
    for ([_]u32{ 1, 2, 7, 8, 9, 15, 16, 17, 31, 32, 33, 64, 127, 512, 999 }) |interval| {
        var stop: u32 = 0;
        while (stop < credits) : (stop += interval) {
            var hook: Hook = .{ .stop = 2 + stop / interval };
            var job = try R.readSession(v, f64, .{
                .cancellation = .{ .context = &hook, .is_requested = Hook.poll },
                .policy = .{ .execution = .{ .metering = true, .cancellation = true, .cancellation_interval = interval } },
            });
            defer job.deinit();
            if (hook.stop % 2 == 0) hook.session = &job;
            const end = try job.advance(2000);
            try t.expectEqual(stop, end.total_work);
            try t.expectEqual(error.Cancelled, end.outcome.?.failure);
            try t.expectEqual(0, job.run().work_used);
        }
    }
}

// Exact midpoint between adjacent positive IEEE values. Generate it with
// an independent integer implementation to test rounding at the boundary.
const Big = std.math.big.int.Managed;
fn midpoint(comptime T: type, gpa: std.mem.Allocator, low: u64) !struct { digits: []u8, power: i32 } {
    const fract = std.math.floatFractionalBits(T);
    const field: i32 = @intCast(low >> fract);
    const bias = if (T == f32) 127 else 1023;
    const one = @as(u64, 1) << fract;
    const m = low % one + if (field == 0) @as(u64, 0) else one;
    const e = (if (field == 0) @as(i32, 1) else field) - bias - fract - 1;
    var x = try Big.initSet(gpa, 2 * m + 1);
    defer x.deinit();
    if (e >= 0) {
        try x.shiftLeft(&x, @intCast(e));
    } else {
        var five = try Big.initSet(gpa, 5);
        defer five.deinit();
        var scale = try Big.init(gpa);
        defer scale.deinit();
        try scale.pow(&five, @intCast(-e));
        try x.mul(&x, &scale);
    }
    return .{ .digits = try x.toString(gpa, 10, .lower), .power = @min(e, 0) };
}
