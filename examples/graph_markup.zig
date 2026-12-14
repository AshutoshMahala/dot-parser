//! Walk a shared label from each node that inherits it. DOT checks the label once.
const std = @import("std");
const dot = @import("dot_parser");
const markup = @import("markup_parser");

const Dot = dot.Profile(.{
    .processors = .{ .markup = markup.Profile(.{}) },
    .policy = .{ .markup = .process, .retention = .{ .markup = true } },
});
const Source = dot.ir.Lowering(.{}).From(Dot);

pub fn main(init: std.process.Init) !void {
    const source = "digraph { node[label=<<b><i>shared</i></b>>]; a; b; c[label=\"plain\"] }";
    var bag = Dot.GrowableDiagnosticBag.init(init.gpa, .{});
    defer bag.deinit();

    const printed = printLabels(init.gpa, source, bag.sink());
    try Dot.console.printDiagnostics(init.io, bag.items(), .{ .source = source });
    return printed;
}

fn printLabels(gpa: std.mem.Allocator, source: []const u8, sink: Dot.DiagnosticSink) !void {
    var result = try Source.parse(gpa, source, .{ .diagnostics = sink });
    defer result.deinit();
    const graph = result.ir() orelse return error.GraphUnavailable;

    var nodes = graph.nodeIterator();
    while (nodes.next()) |node| {
        const label = node.attribute("label") orelse continue;
        var parts = label.value().parts();
        while (parts.next()) |part| {
            const entry = switch (try result.lookupMarkup(part)) {
                .retained => |child| child,
                else => continue,
            };
            const tree = entry.result.parse.document orelse continue;
            var roots = tree.roots();
            while (roots.next()) |root| {
                var children = root.children();
                while (children.next()) |child|
                    std.debug.print("{f}: {s}\n", .{ node.name(), child.raw() });
            }
        }
    }
}

// a: <i>shared</i>
// b: <i>shared</i>
