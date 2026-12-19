//! Follow an edge's effective tail port to the cell that declares it.
const std = @import("std");
const dot = @import("dot_parser");
const markup = @import("markup_parser");

const Dot = dot.Profile(.{
    .processors = .{ .markup = markup.Profile(.{ .ports = true }) },
    .policy = .{ .retention = .{ .markup = true } },
});
const Source = dot.ir.Lowering(.{}).From(Dot);

pub fn main(init: std.process.Init) !void {
    const source =
        \\digraph {
        \\    a:output -> b;
        \\    a [label=<<TABLE><TR><TD PORT="Output">Send</TD></TR></TABLE>>];
        \\}
    ;
    var bag = Dot.GrowableDiagnosticBag.init(init.gpa, .{});
    defer bag.deinit();

    var result = try Source.parse(init.gpa, source, .{ .diagnostics = bag.sink() });
    defer result.deinit();
    try Dot.console.printDiagnostics(init.io, bag.items(), .{ .source = source });
    const graph = result.ir() orelse return error.GraphUnavailable;

    var edges = try graph.edgeIterator(.{});
    defer edges.deinit();
    while (try edges.next()) |edge| {
        // The label can appear after the edge. Its tree is already retained.
        switch (try result.resolveTailPort(edge, .{})) {
            .resolved => |target| std.debug.print("{s}\n", .{target.declaration().element().raw()}),
            .unknown => |why| std.debug.print("Unknown port target ({t})\n", .{why.reason}),
            .compass => |direction| std.debug.print("Compass {t}\n", .{direction}),
            .ambiguous => std.debug.print("Multiple declarations\n", .{}),
            .missing => std.debug.print("No matching declaration\n", .{}),
            .absent => {},
        }
    }
}
