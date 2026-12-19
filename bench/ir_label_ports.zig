//! zig build bench-ir-label-ports -Doptimize=fast
//! Parse times include release. Query timings exclude parse and edge selection.
//! Allocation counts come from separate untimed parses.
const std = @import("std");
const dot = @import("dot_parser");
const markup = @import("markup_parser");
const Tracker = @import("phase_memory.zig").Tracker;
const Allocator = std.mem.Allocator;
const clock = std.Io.Clock.Timestamp;
const IR = dot.ir.Lowering(.{});
const Shape = enum { plain, sparse, shared, distinct, deep, symbolic, short_hit, short_miss, prefix_hit, prefix_miss, repeated, glue, entities };
// Benchmark-only selector. The library has no runtime algorithm switch.
const selected = @hasDecl(dot.processor, "PortAvailability");

fn fixture(a: Allocator, shape: Shape) ![]u8 {
    var buffer: std.Io.Writer.Allocating = .init(a);
    defer buffer.deinit();
    const w = &buffer.writer;
    try w.writeAll("digraph {");
    const label = "label=<<TABLE><TR><TD PORT=\"x\">text</TD></TR></TABLE>>";
    const prefix: [128]u8 = @splat('a');
    const spaces: [4096]u8 = @splat(' ');
    switch (shape) {
        .plain, .shared, .sparse, .distinct => {
            if (shape == .shared) try w.print("node[{s}];", .{label});
            for (0..2000) |i| {
                if (shape == .distinct or (shape == .sparse and i % 100 == 0)) try w.print("a{d}[{s}];", .{ i, label });
                try w.print("a{d}{s}->b{d};", .{ i, if (shape == .plain) "" else ":x", i });
            }
        },
        .deep => {
            try w.writeAll("a:x->b;a[label=<");
            for (0..128) |_| try w.writeAll("<TABLE><TR><TD>");
            try w.writeAll("<TABLE PORT=\"x\"><TR><TD>z</TD></TR></TABLE>");
            for (0..128) |_| try w.writeAll("</TD></TR></TABLE>");
            try w.writeAll(">]");
        },
        .symbolic => {
            try w.print("node[{s}]; edge[tailport=x]; ", .{label});
            try w.writeAll("{");
            for (0..10000) |i| try w.print("a{d};", .{i});
            try w.writeAll("}->{");
            for (0..10000) |i| try w.print("b{d};", .{i});
            try w.writeAll("}");
        },
        else => {
            const long = shape == .prefix_hit or shape == .prefix_miss;
            const request = switch (shape) {
                .glue => "\"a\" /*" ++ spaces ++ "*/ + \"x\"",
                .entities => "\"A&B\"",
                .prefix_hit, .prefix_miss => prefix ++ "x",
                else => "ax",
            };
            try w.print("a:{s}->b;a[label=<<TABLE><TR>", .{request});
            for (0..64) |i| {
                const hit = shape == .repeated or (i == 63 and shape != .short_miss and shape != .prefix_miss);
                if (shape == .entities) {
                    try w.print("<TD PORT=\"A&amp;{s}\">v</TD>", .{if (hit) "B" else "x"});
                } else try w.print("<TD PORT=\"{s}{s}\">v</TD>", .{ if (long) &prefix else "a", if (hit) "x" else "z" });
            }
            try w.writeAll("</TR></TABLE>>]");
        },
    }
    try w.writeAll("}");
    return buffer.toOwnedSlice();
}

fn source(comptime enabled: bool) type {
    const Child = if (enabled) markup.Profile(.{ .ports = true }) else markup.Profile(.{});
    return IR.From(dot.Profile(.{ .processors = .{ .markup = Child }, .policy = .{ .retention = .{ .markup = true } } }));
}

const Path = enum { parse, lower, retained, provider };
fn measure(comptime path: Path, io: std.Io, a: Allocator, shape: Shape, input: []const u8) !void {
    const Source = switch (path) {
        .parse => dot.Profile(.{}),
        .lower => IR,
        .retained, .provider => source(path == .provider),
    };
    var tracker: Tracker = .{ .backing = a };
    // Warm each specialization before sampling. Especially important
    // for the first case on machines with efficiency and performance cores.
    const warm = clock.now(io, .awake);
    var start = warm;
    var measuring = false;
    var reps: u32 = 0;
    var ns: u64 = 0;
    while (ns < 20_000_000) {
        {
            if (path == .parse) {
                var result = Source.parseAndValidate(a, input, dot.diagnostic.discard, .{});
                defer result.deinit(a);
                if (!result.documentValid()) return error.InvalidFixture;
            } else {
                var result = try Source.parse(a, input, .{});
                defer result.deinit();
                if (result.ir() == null) return error.InvalidFixture;
                std.mem.doNotOptimizeAway(result.ir().?);
            }
        }
        reps += 1;
        const now = clock.now(io, .awake);
        ns = @intCast(start.durationTo(now).raw.nanoseconds);
        if (!measuring and ns >= 10_000_000) {
            start = now;
            reps = 0;
            ns = 0;
            measuring = true;
        }
    }
    const alloc = tracker.allocator();
    if (path == .parse) {
        var result = Source.parseAndValidate(alloc, input, dot.diagnostic.discard, .{});
        std.debug.print("{t} {t} {d} {d} {d} {d}\n", .{ shape, path, ns / reps, tracker.live, tracker.peak, tracker.stats[0].allocations });
        result.deinit(alloc);
    } else {
        var result = try Source.parse(alloc, input, .{});
        std.debug.print("{t} {t} {d} {d} {d} {d}\n", .{ shape, path, ns / reps, tracker.live, tracker.peak, tracker.stats[0].allocations });
        result.deinit();
    }
    if (tracker.live != 0) return error.Leak;
}

fn query(io: std.Io, a: Allocator, shape: Shape, input: []const u8) !void {
    const S = source(true);
    var tracker: Tracker = .{ .backing = a };
    var result = try S.parse(tracker.allocator(), input, .{});
    defer result.deinit();
    const graph = result.ir() orelse return error.InvalidFixture;
    var edges = try graph.edgeIterator(.{});
    defer edges.deinit();
    const edge = (try edges.next()).?;
    const before = tracker.stats[0].allocations;
    const options: dot.ir.Options = .{ .limits = .{ .max_pairs = 0, .max_bytes = 0 } };
    var op = try S.resolvePortSession(&result, edge, .tail, .{});
    defer op.deinit();
    const p = op.run();
    const answer = p.outcome.?.success;
    switch (shape) {
        .short_miss, .prefix_miss => if (answer != .missing) return error.WrongAnswer,
        .repeated => if (answer != .ambiguous) return error.WrongAnswer,
        else => if (answer != .resolved) return error.WrongAnswer,
    }
    var ns: u64 = 0;
    var reps: usize = 0;
    const start = clock.now(io, .awake);
    while (ns < 25_000_000) {
        for (0..8) |_| {
            const value = try result.resolveTailPort(edge, options);
            std.mem.doNotOptimizeAway(&value);
        }
        reps += 8;
        ns = @intCast(start.durationTo(clock.now(io, .awake)).raw.nanoseconds);
    }
    if (before != tracker.stats[0].allocations) return error.QueryAllocation;
    std.debug.print("{t} query {d} {d} {d} {d}\n", .{ shape, ns / reps, p.total_work, @sizeOf(@TypeOf(op)), tracker.stats[0].allocations - before });
}

pub fn main(init: std.process.Init) !void {
    const a = init.gpa;
    std.debug.print("shape route ns/operation live_bytes peak_bytes allocations (query: credits session_bytes allocations)\n", .{});
    if (selected) {
        inline for (.{ false, true }) |enabled| {
            const M = markup.Profile(.{ .ports = enabled });
            const D = dot.Profile(.{ .processors = .{ .markup = M }, .policy = .{ .retention = .{ .markup = true } } });
            std.debug.print("# ports={} fragment={d} entry={d} owner={d} result={d}\n", .{ enabled, @sizeOf(M.CheckResult), @sizeOf(D.MarkupResult), @sizeOf(D.CheckResult), @sizeOf(source(enabled).Result) });
        }
    }
    for (std.meta.tags(Shape)) |shape| {
        const input = try fixture(a, shape);
        defer a.free(input);
        if (shape == .plain) {
            try measure(.parse, init.io, a, shape, input);
            try measure(.lower, init.io, a, shape, input);
        } else {
            if (@backingInt(shape) < @backingInt(Shape.short_hit)) {
                try measure(.retained, init.io, a, shape, input);
                if (selected) try measure(.provider, init.io, a, shape, input);
            }
            if (selected) try query(init.io, a, shape, input);
        }
    }
}
