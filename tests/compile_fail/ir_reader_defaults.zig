const dot = @import("dot_parser");
const IR = dot.ir.Lowering(.{});
const R = struct {
    n: u8,
};
export fn rejected(v: *const IR.Graph.ValueView) void {
    _ = v.readAs(R) catch return;
}
