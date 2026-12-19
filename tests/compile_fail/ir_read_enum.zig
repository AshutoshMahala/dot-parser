const dot = @import("dot_parser");
const IR = dot.ir.Lowering(.{});
export fn rejected(v: *const IR.Graph.ValueView) void {
    _ = v.read(enum(u8) { blue, _ }) catch return;
}
