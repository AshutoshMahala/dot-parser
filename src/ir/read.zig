//! Explicit conversion of a single, library-produced value. All three routes
//! consume the same host steps. Only sessions retain error locations.
const std = @import("std");
const support = @import("parser_support");
const execution = @import("execution_policy.zig");
const r = @import("resources.zig");
const scalar = @import("read_scalar.zig");
const custom = @import("read_custom.zig");
const Cursor = @import("read_input.zig").Cursor;
const width = support.logical.ascii_width;
pub const ReadError = scalar.ReadError;
pub const ReadProblem = scalar.ReadProblem;
pub const Error = ReadError || error{ WorkLimit, Cancelled };

pub fn Result(comptime T: type, comptime bounded: bool) type {
    if (@typeInfo(T) == .@"struct") return ResultAs(custom.owned(T), bounded);
    return (if (bounded) Error else ReadError)!T;
}

pub fn ResultAs(comptime R: type, comptime bounded: bool) type {
    const C = custom.For(R);
    return (if (bounded) C.Bounded else C.Direct)!C.Value;
}

pub fn readAs(value: anytype, comptime R: type, comptime bounded: bool, options: r.Options) ResultAs(R, bounded) {
    const Graph = @TypeOf(value.graph.*);
    comptime @import("representation.zig").requireAttributes(Graph.capabilities.attributes);
    var cursor = Cursor(Graph.source_capabilities).init(value);
    var converter: custom.For(R).Converter(false) = .{};
    var remaining = if (bounded) (options.limits orelse value.graph.limits).max_work else {};
    while (true) {
        if (bounded) {
            if (options.cancellation) |hook| if (hook.requested()) return error.Cancelled;
            if (remaining == 0) return error.WorkLimit;
            remaining -= 1;
        }
        if (try converter.step(&cursor)) |answer| return answer;
    }
}

inline fn short(comptime T: type, cursor: anytype, converter: *scalar.Converter(T, false), available: u64) ReadError!?T {
    const text = cursor.shortAscii(available) orelse return null;
    const start = cursor.whole.?.span.start;
    converter.ascii(text, start, start);
    return converter.consume(.end, cursor.whole);
}

pub fn read(value: anytype, comptime T: type) Result(T, false) {
    if (@typeInfo(T) == .@"struct") return readAs(value, custom.owned(T), false, .{});
    const Graph = @TypeOf(value.graph.*);
    comptime @import("representation.zig").requireAttributes(Graph.capabilities.attributes);
    if (@typeInfo(T) == .float) return readFloat(value, T, false, .{});
    var cursor = Cursor(Graph.source_capabilities).init(value);
    var converter: scalar.Converter(T, false) = .{};
    if (try short(T, &cursor, &converter, std.math.maxInt(u64))) |answer| return answer;
    while (true) {
        if (cursor.batch(&converter)) continue;
        if (try converter.consume(cursor.step(), cursor.whole)) |answer| return answer;
    }
}

pub fn readWith(value: anytype, comptime T: type, options: r.Options) Result(T, true) {
    if (@typeInfo(T) == .@"struct") return readAs(value, custom.owned(T), true, options);
    const Graph = @TypeOf(value.graph.*);
    comptime @import("representation.zig").requireAttributes(Graph.capabilities.attributes);
    if (@typeInfo(T) == .float) return readFloat(value, T, true, options);
    const limit = (options.limits orelse value.graph.limits).max_work;
    var cursor = Cursor(Graph.source_capabilities).init(value);
    var converter: scalar.Converter(T, false) = .{};
    if (options.cancellation == null) {
        if (try short(T, &cursor, &converter, limit)) |answer| return answer;
    }
    var remaining = limit;
    while (true) {
        if (options.cancellation) |c| if (c.requested()) return error.Cancelled;
        if (remaining == 0) return error.WorkLimit;
        if (options.cancellation == null and remaining >= width and cursor.batch(&converter)) {
            remaining -= width;
            continue;
        }
        remaining -= 1;
        if (try converter.consume(cursor.step(), cursor.whole)) |answer| return answer;
    }
}

// A successful decimal grammar check also certifies a plain ASCII
// payload. A failed shortcut leaves all syntax and range decisions to
// the streaming converter. The terminal step must be funded as well.
fn readFloat(value: anytype, comptime T: type, comptime bounded: bool, options: r.Options) (if (bounded) Error else ReadError)!T {
    const limit: u64 = if (bounded) (options.limits orelse value.graph.limits).max_work else std.math.maxInt(u64);
    const hook = if (bounded) options.cancellation else null;
    const C = Cursor(@TypeOf(value.graph.*).source_capabilities);
    var converter: scalar.Converter(T, false) = .init();
    var cursor: C = prefix: {
        if (hook != null or value.selected != .written or value.selected.written.len >= limit)
            break :prefix .init(value);
        if (value.encoding() != .ascii and value.encoding() != .utf8) break :prefix .init(value);
        const raw = value.raw().?;
        const quoted = raw.len >= 2 and raw[0] == '"' and raw[raw.len - 1] == '"';
        const s = if (quoted) raw[1 .. raw.len - 1] else raw;
        if (@import("read_float.zig").Decimal(T).short(s)) |x| return x;
        if (bounded) break :prefix .init(value);

        // Reuse the parsed prefix if we meet an escape or another operand.
        const n = converter.parser.span(s);
        if (n == s.len) return converter.parser.finish();
        const closed = quoted and s[n] == '"';
        const offset: u32 = @intCast(n + @intFromBool(quoted) + @intFromBool(closed));
        var rest = C.afterPrefix(value, offset, quoted, closed);
        converter.seen = n != 0;
        if (closed and rest.decimalRun(&converter, std.math.maxInt(u32)) == raw.len - offset)
            return converter.parser.finish();
        break :prefix rest;
    };

    var remaining = limit;
    while (true) {
        if (bounded) {
            if (hook) |cancel| if (cancel.requested()) return error.Cancelled;
            if (remaining == 0) return error.WorkLimit;
            if (!converter.finishing()) {
                if (hook != null) {
                    if (cursor.decimalByte(&converter)) {
                        remaining -= 1;
                        continue;
                    }
                } else {
                    remaining -= cursor.decimalRun(&converter, @intCast(@min(remaining, std.math.maxInt(u32))));
                    if (remaining == 0) return error.WorkLimit;
                }
            }
            remaining -= 1;
        }
        if (try converter.step(&cursor)) |answer| return answer;
        if (!bounded and !converter.finishing()) _ = cursor.decimalRun(&converter, std.math.maxInt(u32));
    }
}

pub fn Session(comptime T: type, comptime config: anytype) type {
    if (@typeInfo(T) == .@"struct") return SessionAs(custom.owned(T), config);
    return Driver(T, null, config);
}

pub fn SessionAs(comptime R: type, comptime config: anytype) type {
    const C = custom.For(R);
    return Driver(C.Value, C, config);
}

fn Driver(comptime T: type, comptime Reader: ?type, comptime config: anytype) type {
    const rep = @import("representation.zig").Identity.from(config);
    comptime @import("representation.zig").requireAttributes(rep.attributes);
    const baseline = comptime execution.resolve(.{}, config.policy);
    const has_hook = config.runtime_policy or baseline.cancellation;
    const Failure = if (Reader) |C| C.Bounded else Error;
    const Converter = if (Reader) |C| C.Converter(true) else scalar.Converter(T, true);
    const floating = Reader == null and @typeInfo(T) == .float;
    const Polling = support.execution.CancellationPolling(has_hook, if (config.runtime_policy) null else baseline.cancellation_interval);
    return struct {
        const Self = @This();
        pub const Options = execution.OptionsFor(config);
        pub const Problem = if (Reader) |C| C.Problem else ReadProblem;
        pub const Outcome = union(enum) { success: T, failure: Failure };
        pub const Progress = struct { work_used: u32, total_work: u64, outcome: ?Outcome };

        cursor: Cursor(rep.encodings),
        converter: Converter = if (floating) .init() else .{},
        max_work: u64,
        total_work: u64 = 0,
        cancellation: if (has_hook) ?r.Cancellation else void,
        effective: if (config.runtime_policy) execution.Effective else void,
        outcome: ?Outcome = null,

        pub fn init(value: anytype, options: Options) !Self {
            const topology = @import("topology.zig");
            const V = @TypeOf(value);
            if (V != topology.GraphWith(rep, false).ValueView and V != topology.GraphWith(rep, true).ValueView)
                @compileError("readSession requires a compatible IR value view");
            const effective = if (config.runtime_policy) try execution.effectiveFor(config, options) else baseline;
            const hook = if (has_hook and effective.cancellation) options.cancellation else null;
            if (hook) |c| if (c.requested()) return error.Cancelled;
            return .{
                .cursor = .init(value),
                .max_work = (options.limits orelse value.graph.limits).max_work,
                .cancellation = if (has_hook) hook else {},
                .effective = if (config.runtime_policy) effective else {},
            };
        }

        /// An unfinished read, cancellation or work limit publishes no problem.
        pub fn problem(self: *const Self) ?Problem {
            const outcome = self.outcome orelse return null;
            const err = switch (outcome) {
                .success => return null,
                .failure => |err| if (Reader != null) switch (err) {
                    error.Cancelled, error.WorkLimit, error.InvalidReader => return null,
                    else => |reason| reason,
                } else switch (err) {
                    error.Cancelled, error.WorkLimit => return null,
                    else => |reason| reason,
                },
            };
            return .{ .reason = err, .location = self.converter.location };
        }

        pub fn advance(self: *Self, budget: u32) (if (config.runtime_policy) execution.Error!Progress else Progress) {
            if (config.runtime_policy) {
                if (!self.effective.metering) return error.MeteringDisabled;
            } else if (!baseline.metering) @compileError("metering is disabled; use run()");
            return self.drive(budget);
        }

        fn progress(self: *const Self, used: u32) Progress {
            return .{ .work_used = used, .total_work = self.total_work, .outcome = self.outcome };
        }
        fn drive(self: *Self, budget: u32) Progress {
            if (self.outcome != null or !execution.pollSession(self, has_hook)) return self.progress(0);
            const interval = if (config.runtime_policy) self.effective.cancellation_interval else baseline.cancellation_interval;
            const grant: u32 = @intCast(@min(budget, self.max_work - self.total_work));
            var polling: Polling = .{};
            var used: u32 = 0;
            while (used < grant) {
                if (has_hook and polling.due(interval) and used != 0 and !execution.pollSession(self, true)) break;
                if (floating) {
                    const available = if (has_hook) @min(grant - used, polling.allowance()) else grant - used;
                    if (!self.converter.finishing()) {
                        const n = if (available == 1)
                            @intFromBool(self.cursor.decimalByte(&self.converter))
                        else
                            self.cursor.decimalRun(&self.converter, available);
                        polling.spend(n);
                        used += n;
                        self.total_work += n;
                        if (n == available) continue;
                    }
                } else if (Reader == null and grant - used >= width and (!has_hook or polling.allowance() >= width) and self.cursor.batch(&self.converter)) {
                    polling.spend(width);
                    used += width;
                    self.total_work += width;
                    continue;
                }
                polling.spend(1);
                used += 1;
                self.total_work += 1;
                const answer = self.converter.step(&self.cursor) catch |err| {
                    self.outcome = .{ .failure = err };
                    break;
                };
                if (answer) |value| {
                    self.outcome = .{ .success = value };
                    break;
                }
            }
            // A pause is distinct from asking for work beyond the total limit.
            if (self.outcome == null and used < budget and (used == 0 or execution.pollSession(self, has_hook)))
                self.outcome = .{ .failure = error.WorkLimit };
            return self.progress(used);
        }
        pub fn run(self: *Self) Progress {
            while (true) {
                const p = self.drive(std.math.maxInt(u32));
                if (p.outcome != null) return p;
            }
        }
        pub fn cancel(self: *Self) void {
            if (self.outcome == null) self.outcome = .{ .failure = error.Cancelled };
        }
        pub fn peakBytes(_: *const Self) usize {
            return 0;
        }
        pub fn deinit(self: *Self) void {
            self.* = undefined;
        }
    };
}
