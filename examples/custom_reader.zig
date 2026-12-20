//! Read an application-specific percentage without joining the operands first.
const std = @import("std");
const dot = @import("dot_parser");

pub fn main(init: std.process.Init) !void {
    const source =
        \\digraph { node [progress="75%"]; a; b [progress="5" + "0%"] }
    ;
    var bag = dot.GrowableDiagnosticBag.init(init.gpa, .{});
    defer bag.deinit();
    var result = try dot.ir.parse(init.gpa, source, .{ .diagnostics = bag.sink() });
    defer result.deinit();
    try dot.console.printDiagnostics(init.io, bag.items(), .{ .source = source });
    const graph = result.ir() orelse return error.GraphUnavailable;

    var nodes = graph.nodeIterator();
    while (nodes.next()) |node| {
        const progress = node.attribute("progress") orelse continue;
        const percent = try progress.value().read(Percent);
        // To choose the reader at the call site, use .readAs(PercentReader).
        std.debug.print("{f}: {d}%\n", .{ node.name(), percent.amount });
    }
}

const Percent = struct {
    amount: u8,
    pub const Reader = PercentReader;
};

const PercentReader = struct {
    pub const Value = Percent;
    pub const Error = error{ ExpectedDigit, OutOfRange, MissingPercent, TrailingText };

    amount: ?u8 = null,
    done: bool = false,

    pub fn feed(self: *@This(), item: dot.logical.Scalar) Error!void {
        const c = item.codepoint;
        if (self.done) return error.TrailingText;
        if (c == '%' and self.amount != null) {
            self.done = true;
            return;
        }
        if (c < '0' or c > '9') return error.ExpectedDigit;
        const next = @as(u16, self.amount orelse 0) * 10 + (c - '0');
        if (next > 100) return error.OutOfRange;
        self.amount = @intCast(next);
    }

    pub fn finish(self: *@This()) Error!?Value {
        if (!self.done) return error.MissingPercent;
        return .{ .amount = self.amount.? };
    }
};
