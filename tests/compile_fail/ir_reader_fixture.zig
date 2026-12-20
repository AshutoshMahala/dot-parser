const dot = @import("dot_parser");
pub const Reader = struct {
    pub const Value = u32;
    pub const Error = error{};
    pub fn feed(_: *@This(), _: dot.logical.Scalar) Error!void {}
    pub fn finish(_: *@This()) Error!?Value {
        return 0;
    }
};
