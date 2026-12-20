const dot = @import("dot_parser");
const IR = dot.ir.Lowering(.{});
const R = struct {
    pub const Value = u32;
    pub const Error = error{ BadColor, Cancelled };
};
export fn rejected(v: *const IR.Graph.ValueView) void {
    _ = v.readAsWith(R, .{}) catch return;
}
