const dot = @import("dot_parser");
const IR = dot.ir.Lowering(.{});
export fn rejected() void {
    _ = IR.readSession(@as(u32, 0), u8, .{}) catch return;
}
