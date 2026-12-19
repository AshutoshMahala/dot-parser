//! Compare incremental enum matchers on identical decoded bytes, independent
//! of parsing or allocation. Mix hits, misses, prefixes and common starts.
const std = @import("std");
const matching = @import("ir_enum");
const iterations = 2048;
const rows = 128;

fn Tags(comptime n: usize) type {
    const all = [_][:0]const u8{
        "box",          "ellipse",         "box3d",         "circle",         "triangle",     "hexagon",       "pentagon",      "rectangle",
        "point",        "diamond",         "trapezium",     "oval",           "doublecircle", "star",          "arrow",         "square",
        "polygon",      "parallelogram",   "house",         "septagon",       "octagon",      "doubleoctagon", "tripleoctagon", "invtriangle",
        "invtrapezium", "invhouse",        "Mdiamond",      "Msquare",        "Mcircle",      "rect",          "none",          "note",
        "tab",          "folder",          "box4",          "component",      "promoter",     "cds",           "terminator",    "utr",
        "primersite",   "restrictionsite", "fivepoverhang", "threepoverhang", "noverhang",    "assembly",      "signature",     "insulator",
        "ribosite",     "rnastab",         "proteasesite",  "proteinstab",    "rpromoter",    "rarrow",        "larrow",        "lpromoter",
        "plaintext",    "plain",           "egg",           "cylinder",       "box5",         "box6",          "box7",          "box8",
    };
    return @Enum(u8, .exhaustive, all[0..n], &std.simd.iota(u8, n));
}

noinline fn run(comptime T: type, comptime strategy: matching.Strategy, input: []const []const u8) usize {
    var sum: usize = 0;
    for (input) |text| {
        var match: matching.Matcher(T, strategy) = .{};
        for (text) |byte| {
            if (!match.feed(byte)) break;
        } else if (match.finish()) |tag| {
            sum += @backingInt(tag) + 1;
        }
    }
    return sum;
}

fn compare(comptime T: type, io: std.Io, w: *std.Io.Writer) !void {
    const names = @typeInfo(T).@"enum".field_names;
    const misses = [_][]const u8{ "boxy", "ellips", "unknown", "Circle" };
    var input: [rows][]const u8 = undefined;
    for (&input, 0..) |*value, i| {
        value.* = if (i % 5 == 0) misses[i % misses.len] else names[(i * 31 + 5) % names.len];
    }
    var expected: usize = 0;
    for (input) |s| {
        inline for (names, 0..) |name, i| {
            if (std.mem.eql(u8, s, name)) expected += i + 1;
        }
    }
    var samples: [2][9]u64 = undefined;
    for (0..11) |round| {
        for (0..2) |index| {
            const choice = (index + round) % 2;
            var sum: usize = 0;
            const start = std.Io.Clock.Timestamp.now(io, .awake);
            for (0..iterations) |_| {
                std.mem.doNotOptimizeAway(&input);
                sum += if (choice == 0) run(T, .direct, &input) else run(T, .sorted, &input);
            }
            const elapsed = start.durationTo(.now(io, .awake)).raw.nanoseconds;
            if (sum != expected * iterations) return error.InconsistentResult;
            if (round >= 2) samples[choice][round - 2] = @intCast(elapsed);
        }
    }
    try w.print("{d}", .{names.len});
    for (&samples) |*series| {
        std.mem.sort(u64, series, {}, std.sort.asc(u64));
        try w.print(",{d:.2}", .{@as(f64, @floatFromInt(series[4])) / (rows * iterations)});
    }
    try w.writeByte('\n');
    try w.flush();
}
pub fn main(init: std.process.Init) !void {
    var buf: [1024]u8 = undefined;
    var output: std.Io.File.Writer = .initStreaming(.stdout(), init.io, &buf);
    const w = &output.interface;
    try w.writeAll("tags,direct_ns,sorted_ns\n");
    inline for (.{ 1, 2, 4, 5, 6, 7, 8, 16, 32, 64 }) |n| try compare(Tags(n), init.io, w);
}
