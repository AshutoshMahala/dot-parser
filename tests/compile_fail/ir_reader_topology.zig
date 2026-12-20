const dot = @import("dot_parser");
const IR = dot.ir.Lowering(.{ .capabilities = .{ .attributes = false } });
const R = @import("ir_reader_fixture.zig").Reader;
export fn rejected() usize {
    return @sizeOf(IR.ReadAsSession(R));
}
