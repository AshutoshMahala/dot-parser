//! zig build bench-ir-graphviz -Doptimize=fast
//! Measure one effective lookup plus conversion. Exclude construction and
//! edge selection. The manual comparator has no shared work limit.
const std = @import("std");
const dot = @import("dot_parser");
const Tracker = @import("phase_memory.zig").Tracker;
const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
const gv = dot.ir.graphviz;
const Mode = enum { manual, read, bounded, budget_1, budget_4096 };
const modes = std.meta.tags(Mode);

fn query(view: anytype, comptime key: gv.Attribute, mode: Mode) !?gv.Value(key) {
    switch (mode) {
        .manual => {
            const winner = if (@TypeOf(view) == IR.Graph.EdgeView)
                try view.attribute(@tagName(key))
            else
                view.attribute(@tagName(key));
            const value = try (winner orelse return null).value().read(gv.Value(key));
            if (gv.Value(key) == f64) {
                const min: f64 = switch (key) {
                    .width => 0.01,
                    .height => 0.02,
                    .fontsize => 1,
                    .penwidth, .arrowsize => 0,
                    else => unreachable,
                };
                if (value < min) return error.BelowMinimum;
            }
            return value;
        },
        .read => return gv.read(view, key),
        .bounded => return gv.readWith(view, key, .{ .limits = .{ .max_bytes = 0 } }),
        .budget_1, .budget_4096 => {
            var op = try IR.graphvizReadSession(view, key, .{});
            defer op.deinit();
            const grant: u32 = if (mode == .budget_1) 1 else 4096;
            while (true) switch (op.advance(grant).outcome orelse continue) {
                .success => |n| return n,
                .failure => |err| return err,
            };
        },
    }
}

fn measure(io: std.Io, out: *std.Io.Writer, tracker: *Tracker, name: []const u8, view: anytype, comptime key: gv.Attribute, expected: ?gv.Value(key)) !void {
    const before = tracker.stats[0].allocations;
    var op = try IR.graphvizReadSession(view, key, .{});
    defer op.deinit();
    const credits = op.run().total_work;
    const n = @max(64, 400000 / credits);
    var samples: [modes.len][9]u64 = undefined;
    for (0..11) |round| {
        for (0..modes.len) |i| {
            const index = (i + round) % modes.len;
            const start = std.Io.Clock.Timestamp.now(io, .awake);
            for (0..n) |_| {
                std.mem.doNotOptimizeAway(&view);
                const answer = query(view, key, modes[index]) catch |err| switch (err) {
                    error.InvalidValue => if (expected == null) continue else return err,
                    else => return err,
                };
                if (expected == null or answer != expected) return error.InconsistentResult;
                std.mem.doNotOptimizeAway(answer);
            }
            const elapsed = start.durationTo(.now(io, .awake)).raw.nanoseconds;
            if (round >= 2) samples[index][round - 2] = @intCast(elapsed);
        }
    }
    const allocations = tracker.stats[0].allocations - before;
    if (allocations != 0 or op.peakBytes() != 0) return error.QueryAllocation;
    for (modes, &samples) |mode, *series| {
        std.mem.sort(u64, series, {}, std.sort.asc(u64));
        const bytes: usize = if (mode == .budget_1 or mode == .budget_4096) @sizeOf(@TypeOf(op)) else 0;
        try out.print("{s},{t},{t},{d:.2},{d},{d},{d}\n", .{
            name,                                          key,   mode,        @as(f64, @floatFromInt(series[4])) / @as(f64, @floatFromInt(n)),
            if (mode == .manual) @as(u64, 0) else credits, bytes, allocations,
        });
    }
}

pub fn main(init: std.process.Init) !void {
    var buf: [4096]u8 = undefined;
    var output: std.Io.File.Writer = .initStreaming(.stdout(), init.io, &buf);
    const out = &output.interface;
    try out.writeAll("case,key,operation,ns_per_value,credits,session_bytes,allocations\n");
    const long: [4096]u8 = @splat('7');
    const source = "strict digraph { a[width=1.5 height=2 fontsize=12 penwidth=3] b[width=\"1\"+\".5\"] " ++
        "c[width=\"1\" /*" ++ long ++ "*/ + \".5\"] d[width=\"" ++ long ++ "x\"] " ++
        "a -> b [arrowsize=1] a -> {b c} [arrowsize=2] }";
    var tracker: Tracker = .{ .backing = init.gpa };
    var result = try IR.parse(tracker.allocator(), source, .{});
    defer result.deinit();
    const g = result.ir() orelse return error.InvalidFixture;
    var nodes = g.nodeIterator();
    const a = nodes.next().?;
    try measure(init.io, out, &tracker, "short", a, .width, 1.5);
    try measure(init.io, out, &tracker, "short", a, .height, 2);
    try measure(init.io, out, &tracker, "short", a, .fontsize, 12);
    try measure(init.io, out, &tracker, "short", a, .penwidth, 3);
    try measure(init.io, out, &tracker, "split", nodes.next().?, .width, 1.5);
    try measure(init.io, out, &tracker, "long_glue", nodes.next().?, .width, 1.5);
    try measure(init.io, out, &tracker, "late_failure", nodes.next().?, .width, null);
    var stream = try g.edgeIterator(.{});
    defer stream.deinit();
    try measure(init.io, out, &tracker, "strict", (try stream.next()).?, .arrowsize, 2);
    var folded = try g.materialize(.{});
    defer folded.deinit();
    var edges = folded.edgeIterator();
    try measure(init.io, out, &tracker, "folded", edges.next().?, .arrowsize, 2);
    try measureEnums(init.io, out, &tracker);
    try out.flush();
}

fn measureEnums(io: std.Io, out: *std.Io.Writer, tracker: *Tracker) !void {
    const source =
        \\strict digraph {
        \\    rankdir=LR outputorder=edgesfirst clusterrank=local
        \\    edge [dir=forward]
        \\    a -> b [dir=none] a -> {b c} [dir=both]
        \\    c -> d [dir="ba" + "ck"] d -> e [dir=BOTH]
        \\}
    ;
    var result = try IR.parse(tracker.allocator(), source, .{});
    defer result.deinit();
    const graph = result.ir() orelse return error.InvalidFixture;
    const root = try graph.scopeView(.root);
    try measure(io, out, tracker, "root", root, .rankdir, .LR);
    try measure(io, out, tracker, "root", root, .outputorder, .edgesfirst);
    try measure(io, out, tracker, "root", root, .clusterrank, .local);
    var stream = try graph.edgeIterator(.{});
    defer stream.deinit();
    try measure(io, out, tracker, "strict", (try stream.next()).?, .dir, .both);
    var folded = try graph.materialize(.{});
    defer folded.deinit();
    var edges = folded.edgeIterator();
    try measure(io, out, tracker, "folded", edges.next().?, .dir, .both);
    _ = edges.next();
    try measure(io, out, tracker, "split", edges.next().?, .dir, .back);
    try measure(io, out, tracker, "invalid_case", edges.next().?, .dir, null);
}
