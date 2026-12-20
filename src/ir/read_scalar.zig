//! Conversion after host decoding. No attribute keys, allocation or graph lookups.
const std = @import("std");
const logical = @import("parser_support").logical;
const enums = @import("read_enum.zig");

pub const ReadError = error{ ImplicitEmpty, EmptyValue, InvalidValue, ValueOverflow, InvalidIdentifier, UnsupportedValueForm, ValueUnderflow };
pub const ReadProblem = struct {
    reason: ReadError,
    location: ?logical.SourceLocation,
};

pub inline fn hostLocation(f: logical.Failure) logical.SourceLocation {
    var loc = f.location;
    // The host stops at '<' before entering the markup operand.
    if (f.reason == .unsupported_form) loc.segment_start = loc.span.start;
    return loc;
}

pub inline fn hostError(f: logical.Failure) ReadError {
    return switch (f.reason) {
        .invalid_encoding => error.InvalidIdentifier,
        .unsupported_form => error.UnsupportedValueForm,
        .invalid_syntax, .unresolved_reference => error.InvalidValue,
    };
}

fn Integer(comptime T: type) type {
    const info = @typeInfo(T).int;
    if (info.bits == 0 or info.bits > 128)
        @compileError("typed IR integer reads require 1 to 128 bits");
    const signed = info.signedness == .signed;
    const U = @Int(.unsigned, @max(8, info.bits));
    return struct {
        magnitude: U = 0,
        negative: bool = false,
        digits: bool = false,

        fn feed(self: *@This(), cp: u21, overflow: bool) error{ InvalidValue, ValueOverflow }!void {
            if (signed and cp == '-' and !self.negative and !self.digits) {
                self.negative = true;
                return;
            }
            if (cp < '0' or cp > '9') return error.InvalidValue;
            self.digits = true;
            // Continue checking the grammar even after the magnitude overflows.
            if (overflow) return;
            const digit: U = @intCast(cp - '0');
            const limit: U = if (signed and self.negative) -std.math.minInt(T) else std.math.maxInt(T);
            if (self.magnitude > limit / 10 or (self.magnitude == limit / 10 and digit > limit % 10))
                return error.ValueOverflow;
            self.magnitude = self.magnitude * 10 + digit;
        }
        fn finish(self: @This()) ?T {
            if (!self.digits) return null;
            if (signed and self.negative) {
                if (self.magnitude == -std.math.minInt(T)) return std.math.minInt(T);
                return -@as(T, @intCast(self.magnitude));
            }
            return @intCast(self.magnitude);
        }
    };
}

const Boolean = enum { true, false };

fn Tags(comptime T: type) type {
    const E = if (T == bool) Boolean else T;
    // Direct candidates win on small enums. The sorted search bounds the
    // number of comparisons per byte for larger sets (bench-ir-enum).
    const count = @typeInfo(E).@"enum".field_names.len;
    const strategy: enums.Strategy = if (count <= 7) .direct else .sorted;
    return struct {
        matcher: enums.Matcher(E, strategy) = .{},

        fn feed(self: *@This(), cp: u21, _: bool) error{InvalidValue}!void {
            if (cp < 128) {
                if (!self.matcher.feed(@intCast(cp))) return error.InvalidValue;
            } else {
                var bytes: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(cp, &bytes) catch unreachable;
                for (bytes[0..n]) |byte| if (!self.matcher.feed(byte)) return error.InvalidValue;
            }
        }
        fn finish(self: @This()) ?T {
            const tag = self.matcher.finish() orelse return null;
            return if (T == bool) tag == .true else tag;
        }
    };
}

/// At most one provisional failure. A syntax error supersedes overflow.
/// The host still runs to the end or its first failure, even after bad syntax.
pub fn Converter(comptime T: type, comptime located: bool) type {
    const floating = T == f32 or T == f64;
    const Parser = switch (@typeInfo(T)) {
        .int => Integer(T),
        .bool, .@"enum" => Tags(T),
        .float => @import("read_float.zig").Decimal(T),
        else => @compileError("typed IR reads require an integer, bool, exhaustive enum, f32 or f64"),
    };
    return struct {
        parser: Parser = .{},
        seen: bool = false,
        failure: ?ReadError = null,
        location: if (located) ?logical.SourceLocation else void = if (located) null else {},

        pub inline fn init() @This() {
            if (!floating) return .{};
            var self: @This() = undefined;
            self.parser = .init();
            self.seen = false;
            self.failure = null;
            if (located) self.location = null;
            return self;
        }

        fn fail(self: *@This(), err: ReadError, loc: ?logical.SourceLocation) ReadError {
            self.failure = err;
            if (located) self.location = loc;
            return err;
        }

        inline fn feed(self: *@This(), cp: u21, loc: logical.SourceLocation) void {
            if (self.failure != null and self.failure.? == error.InvalidValue) return;
            self.seen = true;
            (if (floating) self.parser.feed(cp) else self.parser.feed(cp, self.failure != null)) catch |err| {
                self.failure = err;
                if (located) self.location = loc;
            };
        }

        pub inline fn ascii(self: *@This(), bytes: []const u8, at: u32, segment: u32) void {
            if (self.failure != null and self.failure.? == error.InvalidValue) return;
            if (@typeInfo(T) == .int and bytes.len == logical.ascii_width) {
                // A long zero prefix does not change a zero magnitude. After
                // overflow only syntax can change the conversion result.
                const V = @Vector(logical.ascii_width, u8);
                const digits = @as(V, bytes[0..logical.ascii_width].*) -% @as(V, @splat('0'));
                const largest = @reduce(.Max, digits);
                if (self.failure != null and largest <= 9) return;
                if (self.parser.magnitude == 0 and largest == 0) {
                    self.seen = true;
                    self.parser.digits = true;
                    return;
                }
            }
            for (bytes, 0..) |b, i| self.feed(b, .{
                .span = .{ .start = at + @as(u32, @intCast(i)), .len = 1 },
                .segment_start = segment,
            });
        }

        pub inline fn finishing(self: *@This()) bool {
            return floating and self.parser.phase != .reading;
        }
        pub inline fn step(self: *@This(), cursor: anytype) ReadError!?T {
            if (floating and self.finishing())
                return self.parser.resumeStep() catch |err| self.fail(err, cursor.whole);
            return self.consume(cursor.step(), cursor.whole);
        }
        pub fn consume(self: *@This(), item: logical.Step, enclosing: ?logical.SourceLocation) ReadError!?T {
            switch (item) {
                .pending => return null,
                .failure => |f| return self.fail(hostError(f), if (located) hostLocation(f) else null),
                .scalar => |s| {
                    self.feed(s.codepoint, s.location);
                    return null;
                },
                .end => {
                    if (self.failure) |err| return err;
                    if (!self.seen) return self.fail(if (enclosing == null) error.ImplicitEmpty else error.EmptyValue, enclosing);
                    if (floating) return self.parser.start() catch |err| self.fail(err, enclosing);
                    return self.parser.finish() orelse self.fail(error.InvalidValue, enclosing);
                },
            }
        }
    };
}
