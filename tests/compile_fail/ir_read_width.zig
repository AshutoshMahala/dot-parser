const dot = @import("dot_parser");
const IR = dot.ir.Lowering(.{});
export fn rejected(v: *const IR.Graph.ValueView) void {
    _ = v.read(u129) catch return;
}
