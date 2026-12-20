const dot = @import("dot_parser");
const IR = dot.ir.Lowering(.{});
export fn rejected(v: *const IR.Graph.NodeView) void {
    _ = dot.ir.graphviz.read(v.*, .arrowsize) catch return;
}
