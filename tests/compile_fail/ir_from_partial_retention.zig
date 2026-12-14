const std = @import("std");
const dot = @import("dot_parser");

export fn rejected() void {
    const Source = dot.ir.Lowering(.{}).From(dot.Profile(.{}));
    _ = Source.parsePartial(std.heap.page_allocator, "graph {", .{}) catch {};
}
