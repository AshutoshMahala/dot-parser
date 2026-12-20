const dot = @import("dot_parser");
const IR = dot.ir.Lowering(.{ .source_encodings = &.{.utf16} });
export fn rejected(v: *const IR.Graph.NodeView) void {
    _ = dot.ir.Lowering(.{}).graphvizReadSession(v.*, .width, .{}) catch return;
}
