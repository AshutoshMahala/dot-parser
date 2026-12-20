const dot = @import("dot_parser");
const IR = dot.ir.Lowering(.{});
const R = struct {
    pub const Value = u32;
    pub const Error = error{};
    pub const max_finish_steps: u32 = 0;
    pub fn feed(_: *@This(), _: dot.logical.Scalar) Error!void {}
    pub fn finish(_: *@This()) Error!?Value {
        return 0;
    }
};
export fn rejected(v: *const IR.Graph.ValueView) void {
    _ = IR.readAsSession(v.*, R, .{}) catch return;
}
