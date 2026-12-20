//! Compare one grammar with the same retained input and no owned strings.
//! All fixtures are well-formed DOT string values. Only the final one fails
//! the application grammar. Keep bench-ir-reads independent for comparisons.
const std = @import("std");
const dot = @import("dot_parser");
const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
const Value = IR.Graph.ValueView;
const Mode = enum { logical, read, read_as, bounded, budget_1, budget_4096 };
const modes = std.meta.tags(Mode);

const Digits = struct {
    count: u32,
    pub const Reader = Counter;
};

const Counter = struct {
    pub const Value = Digits;
    pub const Error = error{InvalidDigit};
    count: u32 = 0,

    pub fn feed(self: *@This(), item: dot.logical.Scalar) Error!void {
        if (item.codepoint < '0' or item.codepoint > '9') return error.InvalidDigit;
        self.count += 1;
    }

    pub fn finish(self: *@This()) Error!?Digits {
        return .{ .count = self.count };
    }
};

fn manual(v: Value) !Digits {
    var input = try dot.identifier.LogicalReader(.utf8).init(.{
        .bytes = v.raw().?,
        .origin = v.span().?.start,
    });
    var reader: Counter = .{};
    var rejected = false;
    while (true) switch (input.step()) {
        .pending => {},
        .scalar => |item| if (!rejected) {
            reader.feed(item) catch {
                rejected = true;
            };
        },
        .failure => return error.BadFixture,
        .end => break,
    };
    if (rejected) return error.InvalidDigit;
    return (try reader.finish()).?;
}

fn convert(v: Value, mode: Mode) !Digits {
    switch (mode) {
        .logical => return manual(v),
        .read => return v.read(Digits),
        .read_as => return v.readAs(Counter),
        .bounded => return v.readAsWith(Counter, .{}),
        .budget_1, .budget_4096 => {
            var session = try IR.readAsSession(v, Counter, .{});
            defer session.deinit();
            while (true) {
                const outcome = session.advance(if (mode == .budget_1) 1 else 4096).outcome orelse continue;
                return switch (outcome) {
                    .success => |result| result,
                    .failure => |err| err,
                };
            }
        },
    }
}

fn measure(io: std.Io, out: *std.Io.Writer, name: []const u8, v: Value, expected: ?u32) !void {
    const n = @max(64, 131072 / v.raw().?.len);
    var samples: [modes.len][9]u64 = undefined;
    for (0..11) |round| {
        for (0..modes.len) |i| {
            const index = (i + round) % modes.len;
            const start = std.Io.Clock.Timestamp.now(io, .awake);
            for (0..n) |_| {
                std.mem.doNotOptimizeAway(&v);
                const got: ?u32 = if (convert(v, modes[index])) |result| result.count else |err| switch (err) {
                    error.InvalidDigit => null,
                    else => return err,
                };
                if (got != expected) return error.InconsistentResult;
                std.mem.doNotOptimizeAway(got);
            }
            const elapsed = start.durationTo(.now(io, .awake)).raw.nanoseconds;
            if (round >= 2) samples[index][round - 2] = @intCast(elapsed);
        }
    }
    for (modes, &samples) |mode, *series| {
        std.mem.sort(u64, series, {}, std.sort.asc(u64));
        const session_bytes: usize = switch (mode) {
            .budget_1, .budget_4096 => @sizeOf(IR.ReadAsSession(Counter)),
            else => 0,
        };
        try out.print("{s},{t},{d:.2},{d}\n", .{
            name, mode, @as(f64, @floatFromInt(series[4])) / @as(f64, @floatFromInt(n)), session_bytes,
        });
    }
}

pub fn main(init: std.process.Init) !void {
    var buf: [4096]u8 = undefined;
    var output: std.Io.File.Writer = .initStreaming(.stdout(), init.io, &buf);
    const out = &output.interface;
    try out.writeAll("case,operation,ns_per_value,session_bytes\n");
    const long: [4096]u8 = @splat('7');
    const source = "graph {a[v=1234] b[v=\"12\" + \"34\"] c[v=\"1\" /* " ++ long ++ " */ + \"234\"] d[v=\"" ++ long ++ "x\"]}";
    var result = try IR.parse(init.gpa, source, .{});
    defer result.deinit();
    var nodes = result.ir().?.nodeIterator();
    for ([_][]const u8{ "short", "split", "long_glue", "late_failure" }, [_]?u32{ 4, 4, 4, null }) |name, expected| {
        try measure(init.io, out, name, nodes.next().?.attribute("v").?.value(), expected);
    }
    try out.flush();
}
