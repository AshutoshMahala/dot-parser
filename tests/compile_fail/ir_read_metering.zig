const dot = @import("dot_parser");
const IR = dot.ir.Lowering(.{});
export fn rejected(s: *IR.ReadSession(bool)) void {
    _ = s.advance(1);
}
