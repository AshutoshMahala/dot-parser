const dot = @import("dot_parser");
const markup = @import("markup_parser");
const IR = dot.ir.Lowering(.{});
const Dot = dot.Profile(.{
    .processors = .{ .markup = markup.Profile(.{ .ports = true }) },
    .policy = .{ .retention = .{ .markup = false } },
});
export fn rejected() void {
    const result: IR.From(Dot).Result = undefined;
    const edge: IR.Graph.EdgeView = undefined;
    _ = result.resolveTailPort(edge, .{}) catch {};
}
