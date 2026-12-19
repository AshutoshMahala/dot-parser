//! Compare conversion of the same retained value. Parsing, key lookup and
//! allocation tracking are outside the timed region. The reference conversion
//! agrees on these fixtures, not on every spelling accepted by std.fmt.
const std = @import("std");
const dot = @import("dot_parser");
const Tracker = @import("phase_memory.zig").Tracker;
const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
const Value = IR.Graph.ValueView;
const Mode = enum { read, bounded, budget_1, budget_4096, owned };
const modes = std.meta.tags(Mode);
const Small = enum { circle, box, rectangle, ellipse };
const Large = enum {
    circle,
    box,
    rectangle,
    ellipse,
    box3d,
    pentagon,
    diamond,
    polygon,
    note,
    tab,
    egg,
    star,
    octagon,
    oval,
    hexagon,
    square,
    house,
    cylinder,
    rect,
    point,
    plaintext,
    doublecircle,
    invhouse,
    triangle,
    folder,
    plain,
    signature,
    arrow,
    septagon,
    trapezium,
    component,
    none,
};

fn convert(comptime T: type, v: Value, mode: Mode, gpa: std.mem.Allocator) !?T {
    const result = switch (mode) {
        .read => v.read(T),
        .bounded => v.readWith(T, .{}),
        .budget_1, .budget_4096 => blk: {
            var op = try IR.readSession(v, T, .{});
            defer op.deinit();
            while (true) {
                if (op.advance(if (mode == .budget_1) 1 else 4096).outcome) |outcome| {
                    break :blk switch (outcome) {
                        .success => |answer| answer,
                        .failure => |err| err,
                    };
                }
            }
        },
        .owned => {
            const bytes = try v.toString(gpa);
            defer gpa.free(bytes);
            if (@typeInfo(T) == .float) return try std.fmt.parseFloat(T, bytes);
            if (T != u32) return std.meta.stringToEnum(T, bytes);
            return std.fmt.parseInt(T, bytes, 10) catch |err| switch (err) {
                error.InvalidCharacter => null,
                else => return err,
            };
        },
    };
    return result catch |err| switch (err) {
        error.InvalidValue => null,
        else => return err,
    };
}

fn measure(init: std.process.Init, out: *std.Io.Writer, name: []const u8, v: Value, comptime T: type, expected: ?T) !void {
    const n = @max(64, 131072 / v.raw().?.len);
    var samples: [modes.len][9]u64 = undefined;
    for (0..11) |round| {
        for (0..modes.len) |i| {
            const index = (i + round) % modes.len;
            const start = std.Io.Clock.Timestamp.now(init.io, .awake);
            for (0..n) |_| {
                std.mem.doNotOptimizeAway(&v);
                const got = try convert(T, v, modes[index], init.gpa);
                if (got != expected) return error.InconsistentResult;
                std.mem.doNotOptimizeAway(got);
            }
            const elapsed = start.durationTo(.now(init.io, .awake)).raw.nanoseconds;
            if (round >= 2) samples[index][round - 2] = @intCast(elapsed);
        }
    }
    for (modes, &samples) |mode, *series| {
        var tracker: Tracker = .{ .backing = init.gpa };
        if (try convert(T, v, mode, tracker.allocator()) != expected or tracker.live != 0)
            return error.InconsistentResult;
        std.mem.sort(u64, series, {}, std.sort.asc(u64));
        const session_bytes: usize = switch (mode) {
            .budget_1, .budget_4096 => @sizeOf(IR.ReadSession(T)),
            else => 0,
        };
        try out.print("{s},{t},{d:.2},{d},{d},{d}\n", .{
            name,                         mode,         @as(f64, @floatFromInt(series[4])) / @as(f64, @floatFromInt(n)),
            tracker.stats[0].allocations, tracker.peak, session_bytes,
        });
    }
    try out.flush();
}

pub fn main(init: std.process.Init) !void {
    var buf: [4096]u8 = undefined;
    var output: std.Io.File.Writer = .initStreaming(.stdout(), init.io, &buf);
    const out = &output.interface;
    try out.writeAll("case,operation,ns_per_value,allocations,peak_bytes,session_bytes\n");
    const zeros: [4094]u8 = @splat('0');
    const source = "graph {a[v=42]; b[v=\"4\" + \"2\"]; c[v=\"" ++ zeros ++ "42\"]; d[v=\"42x\"]; e[v=rectangle]}";
    var result = try IR.parse(init.gpa, source, .{});
    defer result.deinit();
    const graph = result.ir() orelse return error.BadFixture;
    var nodes = graph.nodeIterator();
    for ([_][]const u8{ "short", "split", "long", "invalid" }, 0..) |name, i| {
        try measure(init, out, name, nodes.next().?.attribute("v").?.value(), u32, if (i == 3) null else 42);
    }
    const tag = nodes.next().?.attribute("v").?.value();
    try measure(init, out, "enum_4", tag, Small, .rectangle);
    try measure(init, out, "enum_32", tag, Large, .rectangle);

    var digits: [4096]u8 = undefined;
    for (&digits, 0..) |*digit, i| digit.* = "314159265358979"[i % 15];
    digits[1] = '.';
    const src = try std.fmt.allocPrint(init.gpa,
        \\graph {{ a[v=-3.25]; b[v="3.14" /* part */ + "159e-1"]; c[v="{s}"] }}
    , .{&digits});
    defer init.gpa.free(src);
    var floats = try IR.parse(init.gpa, src, .{});
    defer floats.deinit();
    const values = floats.ir() orelse return error.BadFixture;
    inline for (.{ f32, f64 }) |T| {
        var it = values.nodeIterator();
        try measure(init, out, @typeName(T) ++ "_short", it.next().?.attribute("v").?.value(), T, -3.25);
        try measure(init, out, @typeName(T) ++ "_split", it.next().?.attribute("v").?.value(), T, 0.314159);
        try measure(init, out, @typeName(T) ++ "_long", it.next().?.attribute("v").?.value(), T, try std.fmt.parseFloat(T, &digits));
    }
}
