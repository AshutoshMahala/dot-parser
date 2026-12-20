const dot = @import("dot_parser");
const IR = dot.ir.Lowering(.{});
const R = struct {
    pub const Value = u32;
    pub const Error = error{};
    pub fn feed(_: *@This(), _: u21) Error!void {}
};
export fn rejected(v: *const IR.Graph.ValueView) void {
    _ = v.readAs(R) catch return;
}
