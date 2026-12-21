//! Read the requested layout direction and arrowheads. Both edges remain directed.
const std = @import("std");
const dot = @import("dot_parser");
const gv = dot.ir.graphviz;

pub fn main(init: std.process.Init) !void {
    const source =
        \\digraph {
        \\    rankdir=LR
        \\    edge [dir=both]
        \\    a -> b
        \\    b -> c [dir=none]
        \\}
    ;
    var bag = dot.GrowableDiagnosticBag.init(init.gpa, .{});
    defer bag.deinit();
    var result = try dot.ir.parse(init.gpa, source, .{ .diagnostics = bag.sink() });
    defer result.deinit();
    try dot.console.printDiagnostics(init.io, bag.items(), .{ .source = source });
    const graph = result.ir() orelse return error.GraphUnavailable;

    const root = try graph.scopeView(.root);
    if (try gv.read(root, .rankdir)) |direction|
        std.debug.print("rankdir={t}\n", .{direction});

    var edges = try graph.edgeIterator(.{});
    defer edges.deinit();
    while (try edges.next()) |edge| {
        const arrows = try gv.read(edge, .dir);
        std.debug.print("{f} -> {f} dir={?t}\n", .{ edge.from().name(), edge.to().name(), arrows });
    }
}
