//! Compile-time contract for one application-defined conversion. The host
//! owns the cursor, work accounting, failure precedence and source locations.
const std = @import("std");
const logical = @import("parser_support").logical;
const scalar = @import("read_scalar.zig");

pub fn owned(comptime T: type) type {
    if (!@hasDecl(T, "Reader") or @TypeOf(T.Reader) != type)
        @compileError("typed IR struct reads require pub const Reader = ... or an explicit readAs reader");
    if (For(T.Reader).Value != T)
        @compileError("typed IR reader Value must match the destination struct");
    return T.Reader;
}

fn validate(comptime R: type) void {
    if (@typeInfo(R) != .@"struct") @compileError("an IR reader must be a struct");
    for (@typeInfo(R).@"struct".field_attrs) |attr| {
        if (attr.default_value_ptr == null) @compileError("IR reader fields must have defaults");
    }
    if (!@hasDecl(R, "Value") or @TypeOf(R.Value) != type)
        @compileError("an IR reader must declare pub const Value");
    switch (@typeInfo(R.Value)) {
        .type, .noreturn, .comptime_float, .comptime_int, .undefined, .null, .enum_literal, .@"opaque", .@"fn" => @compileError("IR reader Value must be a runtime value type"),
        else => {},
    }
    if (!@hasDecl(R, "Error") or @TypeOf(R.Error) != type or @typeInfo(R.Error) != .error_set)
        @compileError("IR reader Error must be a finite error set");
    const names = @typeInfo(R.Error).error_set.error_names orelse @compileError("IR reader Error must be a finite error set");
    @setEvalBranchQuota(2000 + names.len * 100);
    const Reserved = enum {
        Cancelled,
        WorkLimit,
        InvalidReader,
        InvalidCancellationInterval,
        MeteringDisabled,
        ImplicitEmpty,
        EmptyValue,
        InvalidIdentifier,
        UnsupportedValueForm,
    };
    for (names) |name| {
        if (@hasField(Reserved, name)) @compileError("reserved IR reader error: " ++ name);
    }
    if (!@hasDecl(R, "feed") or @TypeOf(R.feed) != fn (*R, logical.Scalar) R.Error!void)
        @compileError("IR reader requires pub fn feed(*R, dot.logical.Scalar) Error!void");
    if (!@hasDecl(R, "finish") or @TypeOf(R.finish) != fn (*R) R.Error!?R.Value)
        @compileError("IR reader requires pub fn finish(*R) Error!?Value");
    if (@hasDecl(R, "max_finish_steps")) {
        const n = R.max_finish_steps;
        if ((@TypeOf(n) != u32 and @TypeOf(n) != comptime_int) or n < 1 or n > std.math.maxInt(u32))
            @compileError("IR reader max_finish_steps must be a positive u32");
    }
}

pub fn For(comptime R: type) type {
    comptime validate(R);
    const limit: u32 = if (@hasDecl(R, "max_finish_steps")) R.max_finish_steps else 1;
    return struct {
        pub const Value = R.Value;
        const Conversion = scalar.ReadError || R.Error;
        pub const Direct = Conversion || error{InvalidReader};
        pub const Bounded = Direct || error{ WorkLimit, Cancelled };
        pub const Problem = struct { reason: Conversion, location: ?logical.SourceLocation };

        pub fn Converter(comptime located: bool) type {
            return struct {
                reader: R = .{},
                seen: bool = false,
                rejected: ?R.Error = null,
                location: if (located) ?logical.SourceLocation else void = if (located) null else {},
                // The first finish call shares the host's end credit.
                finishes: if (limit > 1) u32 else void = if (limit > 1) 0 else {},

                pub fn step(self: *@This(), cursor: anytype) Direct!?Value {
                    if (limit > 1 and self.finishes != 0) return self.finish(cursor.whole);
                    switch (cursor.step()) {
                        .pending => return null,
                        .failure => |f| {
                            if (located) self.location = scalar.hostLocation(f);
                            return scalar.hostError(f);
                        },
                        .scalar => |item| {
                            // Drain the remaining host input after rejection. A later
                            // bad encoding or markup operand takes precedence.
                            if (self.rejected == null) {
                                self.seen = true;
                                self.reader.feed(item) catch |err| {
                                    self.rejected = err;
                                    if (located) self.location = item.location;
                                };
                            }
                            return null;
                        },
                        .end => {
                            if (self.rejected) |err| return err;
                            if (!self.seen) {
                                if (located) self.location = cursor.whole;
                                return if (cursor.whole == null) error.ImplicitEmpty else error.EmptyValue;
                            }
                            return self.finish(cursor.whole);
                        },
                    }
                }

                fn finish(self: *@This(), whole: ?logical.SourceLocation) Direct!?Value {
                    const answer = self.reader.finish() catch |err| {
                        if (located) self.location = whole;
                        return err;
                    };
                    if (answer != null) return answer;
                    if (limit == 1) return error.InvalidReader;
                    self.finishes += 1;
                    if (self.finishes == limit) return error.InvalidReader;
                    return null;
                }
            };
        }
    };
}

// Exercise real built-in conversions through the public contract without
// routing the optimized built-in reads through an adapter.
fn TestReader(comptime T: type) type {
    return struct {
        pub const Value = T;
        pub const Error = error{ InvalidValue, ValueOverflow, ValueUnderflow };
        pub const max_finish_steps = if (@typeInfo(T) == .float) 4096 else 1;
        converter: scalar.Converter(T, false) = .{},

        pub fn feed(self: *@This(), item: logical.Scalar) Error!void {
            _ = self.converter.consume(.{ .scalar = item }, null) catch unreachable;
        }
        pub fn finish(self: *@This()) Error!?T {
            if (@typeInfo(T) == .float and self.converter.finishing()) return self.converter.parser.resumeStep() catch |err| switch (err) {
                error.EmptyValue => unreachable,
                else => |reason| return reason,
            };
            return self.converter.consume(.end, null) catch |err| switch (err) {
                error.InvalidValue, error.ValueOverflow, error.ValueUnderflow => |reason| return reason,
                else => unreachable,
            };
        }
    };
}

test "built-in grammars agree through the custom interface including resumable rounding" {
    const dot = @import("../root.zig");
    const IR = dot.ir.Lowering(.{ .policy = .{ .execution = .{ .metering = true } } });
    const Tag = enum { red, green };
    const src =
        \\graph {a[v=255] b[v=256] c[v="256x"] d[v="gr"+"een"] e[v=false]
        \\f[v="1.000000059604644775390625"] g[v="1.00000000000000011102230246251565404236316680908203125"]
        \\h[v="1e-999"] i[v="1e999"] }
    ;
    var r = try IR.parse(std.testing.allocator, src, .{});
    defer r.deinit();
    var it = r.ir().?.nodeIterator();
    inline for (.{ u8, u8, u8, Tag, bool, f32, f64, f64, f64 }) |T| {
        const v = it.next().?.attribute("v").?.value();
        var original = try IR.readSession(v, T, .{});
        defer original.deinit();
        var adapter = try IR.readAsSession(v, TestReader(T), .{});
        defer adapter.deinit();
        const end = original.run();
        while (adapter.advance(1).outcome == null) {}
        try std.testing.expectEqual(end.total_work, adapter.total_work);
        switch (end.outcome.?) {
            .failure => |err| try std.testing.expectEqual(err, adapter.outcome.?.failure),
            .success => |value| try std.testing.expectEqual(value, adapter.outcome.?.success),
        }
    }
}
