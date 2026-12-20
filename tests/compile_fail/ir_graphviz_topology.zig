const dot = @import("dot_parser");
const IR = dot.ir.Lowering(.{ .capabilities = .{ .attributes = false } });
export fn rejected(v: *const IR.Graph.NodeView) void {
    _ = dot.ir.graphviz.read(v.*, .width) catch return;
}
