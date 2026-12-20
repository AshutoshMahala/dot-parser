const dot = @import("dot_parser");
const IR = dot.ir.Lowering(.{});
const R = struct {
    pub const Reader = @import("ir_reader_fixture.zig").Reader;
};
export fn rejected(v: *const IR.Graph.ValueView) void {
    _ = v.read(R) catch return;
}
