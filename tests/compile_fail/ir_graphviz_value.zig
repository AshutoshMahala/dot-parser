const dot = @import("dot_parser");
const IR = dot.ir.Lowering(.{});
export fn rejected(v: *const IR.Graph.ValueView) void {
    _ = dot.ir.graphviz.read(v.*, .width) catch return;
}
