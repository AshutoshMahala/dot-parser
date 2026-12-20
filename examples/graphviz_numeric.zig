//! Read requested widths in inches, including inherited and split values.
const std = @import("std");
const dot = @import("dot_parser");

pub fn main(init: std.process.Init) !void {
    const source =
        \\digraph {
        \\    node [width=1.5]
        \\    a
        \\    b [width="0" + ".5"]
        \\    c [width=0]
        \\    d [width="3px"]
        \\}
    ;
    var bag = dot.GrowableDiagnosticBag.init(init.gpa, .{});
    defer bag.deinit();
    var result = try dot.ir.parse(init.gpa, source, .{ .diagnostics = bag.sink() });
    defer result.deinit();
    try dot.console.printDiagnostics(init.io, bag.items(), .{ .source = source });
    const graph = result.ir() orelse return error.GraphUnavailable;

    var nodes = graph.nodeIterator();
    while (nodes.next()) |node| {
        const width = dot.ir.graphviz.read(node, .width) catch |err| switch (err) {
            error.BelowMinimum, error.InvalidValue => {
                std.debug.print("{f} {s}\n", .{ node.name(), @errorName(err) });
                continue;
            },
            else => return err,
        };
        if (width) |n| std.debug.print("{f} {d}\n", .{ node.name(), n });
    }
}
